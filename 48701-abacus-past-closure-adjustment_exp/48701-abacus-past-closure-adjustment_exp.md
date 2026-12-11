# Abacus past-closure adjustment bypass — AuditVault 48701

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48701.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/reentrancy/single-function · vuln/logic/missing-check

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 48701 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/48701-abacus-past-closure-adjustment.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

adjustTicketInfo does not reject a ticket whose closure has already been finalized.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/48701-abacus-past-closure-adjustment.sol](test/48701-abacus-past-closure-adjustment.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

## Root cause

The vulnerable operation omits the validation or state update required by the report, so the resulting state no longer matches the intended invariant.

## Preconditions

The affected entry point is deployed and reachable; no privileged role is needed in this reduced reproduction.

## Attack walkthrough

1. Deploy the reduced victim from `Exploit`.
2. Execute the reported call sequence.
3. Assert the resulting state mismatch in `test_exploit`.

## Diagrams

```mermaid
flowchart TD
    A[Attacker] --> B[Vulnerable entry point]
    B --> C[Missing check or state update]
    C --> D[Incorrect state / denial of service]
```

## Remediation

Validate caller-controlled inputs and perform the accounting/state transition atomically before any external effect. Add a regression test for the reported invariant.

## Fix

**Reject closures from before the position started in adjustTicketInfo.** `adjustTicketInfo` now
requires the closure's epoch to be at or after the trader's `startEpoch`, so a closure that was
already settled when the position was bought can no longer be counted in place of a later,
loss-making closure. The original reduced model had no epochs, positions or losses (its
`adjustTicketInfo` only incremented a counter), so the patched copy restores the minimal `Vault`
bookkeeping the bug lives in, with the fix applied; the `Exploit` is unchanged.

```diff
 contract Vulnerable {
-    mapping(uint256 => bool) public closed; uint256 public adjustment; function close(uint256 id) external { closed[id] = true; } function adjustTicketInfo(uint256) external { adjustment++; }
+    // Model of the Vault: every NFT closure gets a closure number and the epoch it happened in. The trader (the deployer) holds a position
+    // for epochs startEpoch..unlockEpoch and must adjust once for each closure after its purchase (adjustmentsDue) before it can sell;
+    // adjusting an in-range closure applies its loss (internalAdjustment). adjustment counts the trader's adjustments since the purchase.
+    mapping(uint256 => bool) public closed; uint256 public adjustment; uint256 public currentEpoch; uint256 public closures; uint256 public closuresAtPurchase;
+    mapping(uint256 => uint256) public epochOfClosure; mapping(uint256 => uint256) public lossOfClosure; address public trader; uint256 public startEpoch; uint256 public unlockEpoch; uint256 public value;
+    constructor() { currentEpoch = 3; _close(9, 10); currentEpoch = 6; trader = msg.sender; startEpoch = 6; unlockEpoch = 10; value = 100; closuresAtPurchase = closures; currentEpoch = 7; } // report PoC: closure #1 in epoch 3, the trader buys epochs 6..10 in epoch 6 (adjustmentsMade = adjustmentsRequired), now epoch 7
+    function close(uint256 id) external { _close(id, 10); } // NFT id closes in the current epoch at a loss of 10
+    function _close(uint256 id, uint256 loss) internal { closed[id] = true; closures++; epochOfClosure[closures] = currentEpoch; lossOfClosure[closures] = loss; }
+    function adjustTicketInfo(uint256 closure) external {
+        require(closure >= 1 && closure <= closures, "no such closure"); uint256 epoch = epochOfClosure[closure];
+        require(epoch >= startEpoch, "past closure"); // FIX: a closure before the position started was settled at purchase; it can no longer stand in for a closure the trader owes
+        adjustment++;
+        if (epoch > unlockEpoch) return; // closed after the position ended: counts, no loss
+        value -= lossOfClosure[closure]; // internalAdjustment
+    }
+    function adjustmentsDue() public view returns (uint256) { return closures - closuresAtPurchase; }
+    function sell() external returns (uint256 v) { require(msg.sender == trader, "not trader"); require(adjustment == adjustmentsDue(), "adjust first"); v = value; value = 0; }
 }
```

**Why it stops the exploit.** In the patched model the exploit holds a position for epochs 6..10
worth 100, bought in epoch 6 after closure #1 (epoch 3). `bug.close(1)` creates closure #2 in
epoch 7 with a loss of 10, which the trader owes. The exploit then calls `bug.adjustTicketInfo(1)`,
naming the past closure #1 instead. Its epoch 3 is before `startEpoch` 6, so the call reverts with
"past closure" and the whole `attack()` reverts: `adjustment` stays 0, `success` is false and the
position still has closure #2's loss to apply. On the original code the past closure was counted
(`adjustment` became 1), which is how the report's attacker filled its required adjustments with
closures A, B, C and never applied the losses of D, E, F.

**Provenance.** OtterSec's report (Robert Chen,
[AuditVault finding 48701](https://github.com/Auditware/AuditVault/blob/main/findings/48701.md))
traces the bug to the early return in `adjustTicketInfo` for `trader.startEpoch > epochOfClosure`,
which counts a past closure without running `internalAdjustment`. It recommends removing that
condition, and its Patch note says Abacus did so in commit `e25baa9`; the finding links no public
repository, so the commit could not be inspected. What the shipped change does to a past closure
depends on `internalAdjustment`, whose code the report does not publish, so it cannot be reproduced
faithfully in this reduced model. The patch instead implements the fix's intent directly: a closure
from before `startEpoch` is rejected and is not counted, while closures after `unlockEpoch` still
count without a loss, as in the shipped code. The model has a single trader and no NFTs, tickets
or ETH; `sell` only returns the position's value. Its constructor replays the report's PoC history
in one closure (the report uses three past closures). The vulnerability-class tag
`vuln/reentrancy/single-function` above comes from AuditVault's tagging; the report describes a
missing check, not reentrancy.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48701-abacus-past-closure-adjustment.sol](patch/src/test/48701-abacus-past-closure-adjustment.sol);
[test/48701-abacus-past-closure-adjustment_patch.sol](test/48701-abacus-past-closure-adjustment_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: after `close(1)`, `adjustTicketInfo(1)` is counted and `adjustment` is 1, so `success` is true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with "past closure"; `adjustment` stays 0, the position's value stays 100; with closure #2 owed, `adjustTicketInfo(1)` still reverts |
| `test_patched_inRangeAdjustmentAndSellStillWork` (functionality) | PASS: selling before adjusting reverts with "adjust first"; adjusting closure #2 applies its loss of 10 and the trader sells for 90 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops in `attack()` where
`bug.adjustTicketInfo(1)` comes back with the "past closure" revert.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/48701.md
- Original report: https://abacus.wtf/
- Synthetic reduction: test/48701-abacus-past-closure-adjustment.sol (local reduction)

*Reference: [AuditVault finding 48701](https://github.com/Auditware/AuditVault/blob/main/findings/48701.md)*

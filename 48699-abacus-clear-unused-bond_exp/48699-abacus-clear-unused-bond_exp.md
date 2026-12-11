# Abacus clearUnusedBond drains credits — AuditVault 48699

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48699.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/access-control/missing-modifier · vuln/logic/state-update

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 48699 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/48699-abacus-clear-unused-bond.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

clearUnusedBond lacks the bond-owner restriction and can erase all outstanding credit bonds.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/48699-abacus-clear-unused-bond.sol](test/48699-abacus-clear-unused-bond.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Decrement the epoch's credit total when a bond is spent.** `sendToVault` now subtracts the
spent amount from `totalCreditPerEpoch` of the bond's epoch, so `clearUnusedBond` pays out only
credit that was never spent. The original reduced model had no epochs and no spending (its
`clearUnusedBond` just set `creditsBonds` to 0), so the patched copy restores the minimal
`CreditBonds` accounting the bug lives in, with the fix applied; the `Exploit` is unchanged.
This is the fix Abacus shipped according to OtterSec's report
([AuditVault finding 48699](https://github.com/Auditware/AuditVault/blob/main/findings/48699.md)).

```diff
 contract Vulnerable {
-    uint256 public creditsBonds = 100; function clearUnusedBond() external { creditsBonds = 0; }
+    // Model of CreditBonds: creditsBonds is the ETH held for bonds; a bond bought in epoch e is spent in epoch e+1 (sendToVault),
+    // and whatever epoch e did not spend is cleared afterwards. advanceEpoch() stands in for the epoch clock.
+    uint256 public creditsBonds; uint256 public currentEpoch = 1; mapping(uint256 => uint256) public totalCreditPerEpoch; mapping(uint256 => bool) public epochCleared;
+    constructor() { bond(100); currentEpoch = 2; sendToVault(100); bond(100); currentEpoch = 3; } // report PoC: user A bonds 100 in epoch 1 and spends it in epoch 2; user B bonds 100 in epoch 2
+    function bond(uint256 amount) public { creditsBonds += amount; totalCreditPerEpoch[currentEpoch] += amount; }
+    function sendToVault(uint256 amount) public {
+        creditsBonds -= amount;
+        totalCreditPerEpoch[currentEpoch - 1] -= amount; // FIX (Abacus commits 8c971a8, 5ed34c1): spent credit leaves its epoch's total
+    }
+    function clearUnusedBond() external { uint256 e = currentEpoch - 2; require(!epochCleared[e], "epoch already cleared"); epochCleared[e] = true; uint256 payout = totalCreditPerEpoch[e]; delete totalCreditPerEpoch[e]; creditsBonds -= payout; }
+    function advanceEpoch() external { currentEpoch++; }
 }
```

**Why it stops the exploit.** The attack calls `clearUnusedBond()` in epoch 3, which clears the
ended epoch 1. User A bonded 100 there and spent all of it; with the fix that spend also took
the 100 off `totalCreditPerEpoch[1]`, so the payout is 0. The 100 the contract still holds backs
user B's epoch-2 bond: after the attack `creditsBonds` is still 100, `success` is false, and B can
still pay with the full 100. Without the decrement (the bug) the stale total of 100 is paid out,
`creditsBonds` drops to 0 and B's payment fails, which is what the original model shows.

**Provenance.** OtterSec's report (Robert Chen) traces the bug to `sendToVault` paying for
tickets without decrementing `totalCreditPerEpoch`, so `clearUnusedBond` paid out used and unused
bonds alike. Its remediation is to decrement the used amount in `sendToVault`, and its Patch note
says Abacus did so in commits `8c971a8` and `5ed34c1`; the finding links no public repository, so
the commits themselves could not be inspected. The patch applies that decrement. It is an
accounting fix, not an access-control one: the TL;DR above ("lacks the bond-owner restriction")
does not match the report, and `clearUnusedBond` stays callable by anyone, as it is meant to be.
The model has no users or vaults (`sendToVault` takes only an amount) and `advanceEpoch()` stands
in for time passing; the constructor replays the report's PoC history.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48699-abacus-clear-unused-bond.sol](patch/src/test/48699-abacus-clear-unused-bond.sol);
[test/48699-abacus-clear-unused-bond_patch.sol](test/48699-abacus-clear-unused-bond_patch.sol) runs
the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `clearUnusedBond()` sets `creditsBonds` to 0 and `success` is true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `totalCreditPerEpoch(1)` is 0, `creditsBonds` stays 100 after the attack, `success` is false, user B's `sendToVault(100)` then succeeds |
| `test_patched_clearUnusedBondPaysOnlyUnusedCredit` (functionality) | PASS: a 50 bond in epoch 3 with 30 spent leaves 20 in its total; clearing epoch 2 pays B's unspent 100, a second clear reverts with "epoch already cleared", clearing epoch 3 pays the unused 20 and `creditsBonds` ends at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops in `attack()` right after
`bug.clearUnusedBond()` returns, having paid out nothing for epoch 1.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/48699.md
- Original report: https://abacus.wtf/
- Synthetic reduction: test/48699-abacus-clear-unused-bond.sol (local reduction)

*Reference: [AuditVault finding 48699](https://github.com/Auditware/AuditVault/blob/main/findings/48699.md)*

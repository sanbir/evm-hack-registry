# Abacus transferFrom drops locked ether — AuditVault 48700

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48700.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/incorrect-state-transition

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 48700 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/48700-abacus-locked-ether-transfer.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

Position ownership moves without moving the corresponding ethLocked amount.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/48700-abacus-locked-ether-transfer.sol](test/48700-abacus-locked-ether-transfer.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Move the locked ETH with the position in transferFrom.** The patched `transferFrom` moves the sender's whole trader profile: the ETH locked behind the position goes to the recipient together with the position, and the sender's locked ETH drops to 0. This follows the fix Abacus shipped according to the report ("transfer the entire trader profile to the new user", commit `56e1ef8`). The `Exploit` contract and the attack it runs are unchanged.

The original reduced model kept one global `ethLocked = 100` that `transferFrom` never touches, so it had no per-trader locked ETH to move. The patched copy restores the minimal per-trader accounting the bug lives in: `ethLockedOf` per trader, `seed()` locking 100 for the buyer, `ethLocked()` returning the caller's own locked ETH, and `adjust()` standing in for `internalAdjustment`, which charges `ethLocked`.

```diff
-    mapping(address => uint256) public positions; uint256 public ethLocked = 100; function seed(address who) external { positions[who] = 1; } function transferFrom(address from, address to) external { positions[to] = positions[from]; positions[from] = 0; }
+    // Model of the Vault's trader profile: a trader's positions and the ETH locked behind them (Trader.ethLocked).
+    // seed() stands in for a purchase that locks 100; adjust() stands in for internalAdjustment, which charges ethLocked.
+    mapping(address => uint256) public positions; mapping(address => uint256) public ethLockedOf;
+    function seed(address who) external { positions[who] = 1; ethLockedOf[who] = 100; }
+    function ethLocked() external view returns (uint256) { return ethLockedOf[msg.sender]; } // the caller's own locked ETH
+    function transferFrom(address from, address to) external {
+        positions[to] = positions[from]; positions[from] = 0;
+        ethLockedOf[to] += ethLockedOf[from]; ethLockedOf[from] = 0; // FIX (Abacus commit 56e1ef8): the whole trader profile moves, locked ETH included
+    }
+    function adjust(uint256 cost) external { ethLockedOf[msg.sender] -= cost; }
```

**Why it stops the exploit.** The attack seeds one position with 100 locked behind it, transfers the position to `0xBEEF` and records success if the recipient holds the position while the sender's `ethLocked()` still reads 100. With the fix the 100 moves to `0xBEEF` with the position: the sender's `ethLocked()` reads 0, the recipient's reads 100, `success` stays false and the exploit gains 0. The recipient can also adjust the position it received; per the report, on the original contract its locked ETH was 0 and `internalAdjustment` could not charge it.

**Provenance.** OtterSec's report ([AuditVault finding 48700](https://github.com/Auditware/AuditVault/blob/main/findings/48700.md)) traces the bug to `totalTransferRequested` never being computed, so `traderFrom.ethLocked` was reduced by 0 and the new position was created with 0 locked. It recommends computing `totalTransferRequested` from the positions moved; its Patch note says Abacus instead made `transferFrom` transfer the entire trader profile, fixed in commit `56e1ef8`. The finding links no public repository, so the shipped diff could not be checked; this patch follows the shipped approach in the reduced model. The locked ETH is added to the recipient's balance rather than overwriting it, so a recipient that already holds locked ETH loses none of it.

**Verified with Foundry.** Patched source: [patch/src/test/48700-abacus-locked-ether-transfer.sol](patch/src/test/48700-abacus-locked-ether-transfer.sol); tests: [test/48700-abacus-locked-ether-transfer_patch.sol](test/48700-abacus-locked-ether-transfer_patch.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the position moves to `0xBEEF` while `ethLocked` stays 100 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `success` false; sender's locked ETH 0, recipient's 100 |
| `test_patched_recipientCanAdjustTransferredPosition` (functionality) | PASS: after buying A's position, B adjusts it by 30 (100 to 70); A, with nothing locked, cannot; a second transfer to C adds B's 70 to C's own 100 (170) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" jumps to the return from `transferFrom`, after which the exploit's `ethLocked()` reads 0 instead of 100.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/48700.md
- Original report: https://abacus.wtf/
- Synthetic reduction: test/48700-abacus-locked-ether-transfer.sol (local reduction)

*Reference: [AuditVault finding 48700](https://github.com/Auditware/AuditVault/blob/main/findings/48700.md)*

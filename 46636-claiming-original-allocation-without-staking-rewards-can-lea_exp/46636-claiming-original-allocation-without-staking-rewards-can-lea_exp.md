# Claiming the vested usualS balance first makes the accrued USUAL unclaimable

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/46636-claiming-original-allocation-without-staking-rewards-can-lea.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 USUAL stuck in UsualSP after the vest is claimed |
| **Vulnerable contract** | `UsualSP.claimOriginalAllocation` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Staking balance cleared without a reward checkpoint |

## TL;DR

Vested usualS is the staking balance and it earns USUAL. `claimOriginalAllocation` transfers that balance and never calls `_updateReward`. `earned()` is `balance * unpaid rewardPerToken`, so the 100 USUAL disappears when the balance hits 0. `claimReward` then reverts on `InsufficientUsualSAllocation`. The 100 USUAL stays in the contract. The control snapshots rewards first and pays all 100.

## Background

Cantina's October 2024 Usual phase 2 review. `UsualSP.balanceOf` treats the vested allocation as staked usualS. Users who claim the vest before rewards, which is the natural order, lose the rewards. The protocol fixed this by calling `_updateReward` inside `claimOriginalAllocation` and by dropping the zero-balance guard in `claimReward`.

## The vulnerable code

```solidity
originalClaimed[msg.sender] += amount;
balanceOf[msg.sender] -= amount;
totalSupply -= amount;
// @> VULN: staking balance is cleared here with no _updateReward, so the accrued reward is never snapshotted
require(usualS.transfer(msg.sender, amount), "usualS");
```

`claimReward` still starts with `if (balanceOf[msg.sender] == 0) revert InsufficientUsualSAllocation()`.

## Root cause

Reward debt is computed from the live balance at checkpoint time. Clearing the balance first makes the owed amount zero, and the balance check then refuses the claim entirely. Nothing writes `rewards[user]` before the balance is gone.

## Preconditions

- The user has a vested allocation that is also their staking balance. This run uses 100 usualS.
- `rewardPerTokenStored` is 1e24 and the user has not been checkpointed, so `earned()` is 100.
- 100 USUAL has been funded to UsualSP.

## Attack walkthrough

1. `earned()` is 100 USUAL while the balance is still 100.
2. 100 USUAL is minted into UsualSP.
3. `claimOriginalAllocation` zeros the staking balance and transfers 100 usualS. `_updateReward` does not run.
4. `earned()` is now 0.
5. `claimReward` hits the zero-balance check and reverts.
6. UsualSP still holds 100 USUAL. The user holds the usualS principal and 0 USUAL.
7. The control calls `_updateReward` before the balance is cleared, then `claimReward` pays 100 and leaves UsualSP empty.

## Diagrams

```mermaid
flowchart TD
    A["100 usualS vested, 100 USUAL already earned"] --> B["claimOriginalAllocation zeros balanceOf"]
    B --> C["VULN: usualS is transferred with no reward snapshot"]
    C --> D["earned becomes 0"]
    D --> E["claimReward reverts and 100 USUAL stays in UsualSP"]
    A --> F["Control snapshots rewards first"]
    F --> G["claimReward pays the 100 USUAL"]
```

## Impact

The vester receives the 100 usualS principal and permanently loses the 100 USUAL that had already accrued on it. Those tokens remain in UsualSP with no remaining claim. The control pays the 100 USUAL and still delivers the usualS principal.

## Remediation

Call `_updateReward(msg.sender)` at the start of `claimOriginalAllocation`, and remove the `balanceOf == 0` revert from `claimReward`, which is the patch in the Cantina report.

## Fix

**Checkpoint rewards before the vested allocation leaves the staking balance.**
`claimOriginalAllocation` calls `_updateReward(msg.sender)` right after its authorization check,
while the vested usualS still counts as staked, and `claimReward` no longer reverts when
`balanceOf` is 0. Nothing else changes: the storage layout and the external interface are as
before.

```diff
     function claimOriginalAllocation() external {
         if (originalAllocation[msg.sender] == 0) revert NotAuthorized();
+        _updateReward(msg.sender); // FIX: snapshot the accrued reward while the vested balance still counts
         uint256 amount = _available(msg.sender);
         if (amount == 0) revert AlreadyClaimed();
         originalClaimed[msg.sender] += amount;
         balanceOf[msg.sender] -= amount;
         totalSupply -= amount;
-        // @> VULN: staking balance is cleared here with no _updateReward, so the accrued reward is never snapshotted
         require(usualS.transfer(msg.sender, amount), "usualS");
     }
 
     function claimReward() external returns (uint256) {
-        if (balanceOf[msg.sender] == 0) revert InsufficientUsualSAllocation();
+        // FIX: no zero-balance revert, so rewards snapshotted before the balance was cleared stay claimable
         _updateReward(msg.sender);
```

**Why it stops the exploit.** The loss comes from clearing the 100 usualS staking balance before
`earned()` is written to `rewards[user]`. With the fix, `_updateReward` stores the 100 USUAL first,
so `earned()` is still 100 after the balance is 0, and `claimReward` (no longer blocked by the
balance check) pays it. The run's check that the reward was wiped (`require(earnedAfter == 0)`)
reverts with `wiped`, so the run is rolled back and no USUAL is left in UsualSP. Replaying the
same calls as the vester pays out 100 USUAL and 100 usualS and leaves UsualSP empty.

**Provenance.** Both changes are Cantina's recommendation (Usual phase 2 review, October 2024).
Usual answered that it was fixed in commit `b84ef3f2`, with `removeOriginalAllocation`, which this
PoC does not model, fixed in `c2af66ad`. Usual's contracts repository is not public, so the shipped
diff could not be checked; the patch follows the report's sample code and places the call where
it does.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/46636-claiming-original-allocation-without-staking-rewards-can-lea.sol](patch/src/test/46636-claiming-original-allocation-without-staking-rewards-can-lea.sol);
[test/46636-claiming-original-allocation-without-staking-rewards-can-lea_patch.sol](test/46636-claiming-original-allocation-without-staking-rewards-can-lea_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_claim_allocation_first_locks_rewards` (control, original code) | PASS: 100 USUAL owed, `claimReward` reverts, 100 USUAL stuck in UsualSP |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `wiped`; the same calls as the vester pay 100 USUAL, 0 left in UsualSP |
| `test_patched_bothClaimOrdersPayOnce` (functionality) | PASS: reward-first and vest-first both pay 100 USUAL and 100 usualS once; a second claim pays 0; `AlreadyClaimed` and `NotAuthorized` still hold |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed UsualSP. "Go to the fix" stops on the `_updateReward` call that
snapshots the 100 USUAL before the vest is paid out.

## How to reproduce

```bash
cd 46636-claiming-original-allocation-without-staking-rewards-can-lea_exp
forge test
```

`test_exploit_claim_allocation_first_locks_rewards` asserts a reverted reward claim and 100 USUAL stuck. `test_control_snapshot_before_allocation_pays_rewards` asserts the user receives 100 USUAL. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/46636-claiming-original-allocation-without-staking-rewards-can-lea.md
- Report: https://cdn.cantina.xyz/reports/cantina_usual_phase2_october2024.pdf

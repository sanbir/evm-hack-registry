# Resolv Staking: checkpoint of the zero address zeroes totalEffectiveSupply

> **Vulnerability classes:** vuln/arithmetic/underflow · vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/56917-checkpoint-resets-totaleffectivesupply-mixbytes-none-resolv.md -->
<!-- date: 2025-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice's claimable reward is 0. The fair claim is 1,000. totalEffectiveSupply is 0 while the true effective sum is 1,000 |
| **Vulnerable contract** | `ResolvStaking.updateEffectiveBalance` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Zero-address checkpoint stores a zero total effective supply |

## TL;DR

`updateEffectiveBalance` returns 0 when the user is `address(0)`. `updateCheckpoint` is permissionless and forwards that address. `checkpoint` stores the return value as `totalEffectiveSupply`. Alice still has 1,000 of effective balance. The reward index for the one-second window is advanced against the real supply and is not credited to her. Her own checkpoint then computes `0 - 1,000 + 1,000`, which underflows and reverts. Claimable stays 0. The fair claim is 1,000 reward tokens, and those tokens stay in the staking contract. The control returns the current total for the zero address and credits 1,000.

## Background

MixBytes, Resolv Staking, finding 1. `ResolvStakingCheckpoints.updateEffectiveBalance` at the audited commit returns 0 for the zero address. A later user update then subtracts `oldEffectiveBalance` before adding `newEffectiveBalance`, so a zeroed total reverts and withdrawals cannot land. The recommended fixes are to return the current `totalEffectiveSupply` for the zero address, and to add the new balance before subtracting the old one. The client fixed this in resolv-contracts commit `56f2fe95`. This reduction keeps both lines and shows the reward shortfall: rate `1,000e18` per second, `lastUpdate` of 0, and a block timestamp of 1, so the fair accrual is exactly 1,000. No timestamp warp runs inside `run()`.

## The vulnerable code

```solidity
if (user == address(0)) {
    // @> VULN: returns zero for the zero address, and checkpoint stores that as totalEffectiveSupply
    return 0;
}
// ...
// @> VULN: subtracts the old balance before adding the new one, so a zeroed supply underflows
newTotalEffectiveSupply = total - oldEffectiveBalance + newEffectiveBalance;
```

The recommended change, from the report:

```diff
- return 0;
+ return totalEffectiveSupply;
- newTotalEffectiveSupply = total - oldEffectiveBalance + newEffectiveBalance;
+ newTotalEffectiveSupply = total + newEffectiveBalance - oldEffectiveBalance;
```

## Root cause

The zero address is not a staker, but the function treats it as one and returns a fresh total of 0. `checkpoint` assigns that return value straight into `totalEffectiveSupply`. Reward accrual divides by that total, so a later update cannot credit the index that was already moved. The subtraction order then reverts any real staker's checkpoint.

## Preconditions

- Alice's effective balance and `totalEffectiveSupply` are both 1,000.
- `lastUpdate` is 0. The block timestamp is 1. The reward rate is `1,000e18` per second.
- 1,000 reward tokens sit in the staking contract.
- Anyone can call `updateCheckpoint(address(0))`.

## Attack walkthrough

1. Alice is seeded at 1,000 effective stake. The true sum is 1,000.
2. 1,000 reward tokens are minted to the staking contract. That is the fair claim for the one-second window.
3. The caller checkpoints `address(0)`. The function returns 0, and `totalEffectiveSupply` becomes 0.
4. The reward index was updated against the real 1,000 supply and was not written onto Alice.
5. Alice's checkpoint hits `0 - 1,000 + 1,000` and reverts. Her claimable stays 0.
6. The control returns the existing total for the zero address. The same rate and window credit 1,000.

## Diagrams

```mermaid
flowchart TD
    A["Alice effective balance and total supply are 1000"] --> B["Reward window is 1 second at rate 1000"]
    B --> C["Caller checkpoints the zero address"]
    C --> D["VULN returns 0 and totalEffectiveSupply is stored as 0"]
    D --> E["Alice checkpoint underflows and claimable stays 0"]
    E --> F["Fair claim is 1000 and those tokens stay in the contract"]
    C --> G["Control returns the current total instead of 0"]
    G --> H["Control credits Alice 1000"]
```

## Impact

Alice is owed 1,000 reward tokens and is credited 0. The recorded total effective supply is 0. The sum of effective balances is still 1,000, so reward weight and the supply used for that weight are off by 1,000. The 1,000 tokens remain in the staking contract. The control credits the same 1,000.

## Remediation

Return the current `totalEffectiveSupply` when the user is the zero address, and compute `total + newEffectiveBalance - oldEffectiveBalance`. That is the change in resolv-contracts commit `56f2fe95`.

## Fix

**Return the current totalEffectiveSupply for the zero address.** `updateEffectiveBalance` returns the passed-in `total` when the user is `address(0)`, and `newTotalEffectiveSupply` is `total + newEffectiveBalance - oldEffectiveBalance`. Storage layout and the external interface are unchanged. This is the fix Resolv shipped: the verified `ResolvStakingCheckpoints` library at [`0x253c6e08db15e2912cf3afe5a89f2a7a4d8f2784`](https://etherscan.io/address/0x253c6e08db15e2912cf3afe5a89f2a7a4d8f2784#code) returns `_params.totalEffectiveSupply` for the zero address and adds before subtracting.

```diff
         if (user == address(0)) {
-            // @> VULN: returns zero for the zero address, and checkpoint stores that as totalEffectiveSupply
-            return 0;
+            // FIX: return the current total so checkpoint cannot zero totalEffectiveSupply
+            return total;
         }
         User storage userData = users[user];
         uint256 oldEffectiveBalance = userData.effectiveBalance == 0 ? userStakedBalance : userData.effectiveBalance;
         uint256 newStakedBalance =
             delta >= 0 ? userStakedBalance + uint256(delta) : userStakedBalance - uint256(-delta);
         uint256 newEffectiveBalance = newStakedBalance;
         userData.effectiveBalance = newEffectiveBalance;
         staked[user] = newStakedBalance;
         trueEffectiveSum = trueEffectiveSum - oldEffectiveBalance + newEffectiveBalance;
-        // @> VULN: subtracts the old balance before adding the new one, so a zeroed supply underflows
-        newTotalEffectiveSupply = total - oldEffectiveBalance + newEffectiveBalance;
+        // FIX: add the new balance first, then subtract the old one
+        newTotalEffectiveSupply = total + newEffectiveBalance - oldEffectiveBalance;
```

**Why it stops the exploit.** The run checkpoints `address(0)` after Alice is seeded at 1,000. The patched function returns 1,000, so `totalEffectiveSupply` stays 1,000. Alice's later checkpoint computes `1,000 + 1,000 - 1,000` and credits her 1,000. The run's `require(aliceOk == false, "withdraw checkpoint should revert")` then fails, `run()` reverts, and the seed and mint are rolled back. Replaying the same staking calls after the revert leaves supply at 1,000 and Alice's claimable at 1,000.

**Provenance.** MixBytes recommended both lines ([report](https://github.com/mixbytes/audits_public/blob/master/Resolv/Staking/README.md#1-checkpoint-resets-totaleffectivesupply)). The client commentary names resolv-contracts commit `56f2fe95`; that GitHub repository currently returns 404. The deployed library source is the shipped form of the same two changes, applied here to the PoC reduction (`return total` is the passed-in current supply).

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/56917-checkpoint-resets-totaleffectivesupply-mixbytes-none-resolv.sol](patch/src/test/56917-checkpoint-resets-totaleffectivesupply-mixbytes-none-resolv.sol); [test/56917-checkpoint-resets-totaleffectivesupply-mixbytes-none-resolv_patch.sol](test/56917-checkpoint-resets-totaleffectivesupply-mixbytes-none-resolv_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_supply_zero_rewards_short` (control, original code) | PASS: recorded supply 0, true sum 1,000, claimable 0, fair claim 1,000, 1,000 tokens left in the contract |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdraw checkpoint should revert`; replay keeps supply 1,000 and credits Alice 1,000 |
| `test_patched_checkpointKeepsSupplyAndCredits` (functionality) | PASS: zero-address checkpoint keeps supply 1,000, Alice is credited 1,000, deposit and withdraw deltas update supply to 1,100 and back to 1,000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed staking contract. "Go to the fix" stops on the zero-address return that now yields the current total.

## How to reproduce

```bash
cd 56917-checkpoint-resets-totaleffectivesupply-mixbytes-none-resolv_exp
forge test -vv
```

`test_exploit_supply_zero_rewards_short` asserts a zero recorded supply, a true sum of 1,000, claimable 0, a fair claim of 1,000, and 1,000 tokens left in the contract. `test_control_keeps_supply_and_pays` asserts the fixed path keeps the supply and credits 1,000. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/56917-checkpoint-resets-totaleffectivesupply-mixbytes-none-resolv.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/Resolv/Staking/README.md#1-checkpoint-resets-totaleffectivesupply
- Audited file: https://github.com/resolv-im/resolv-contracts/blob/530d997b010b803691abab53835ad70f780ac5db/contracts/staking/libraries/ResolvStakingCheckpoints.sol#L128
- Fix: https://github.com/resolv-im/resolv-contracts/commit/56f2fe95f87a4e1f51221a366efb4fa697fdb2d0

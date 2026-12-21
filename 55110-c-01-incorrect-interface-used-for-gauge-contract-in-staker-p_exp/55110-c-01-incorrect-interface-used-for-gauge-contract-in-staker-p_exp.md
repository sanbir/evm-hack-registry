# Roots Staker — the wrong getReward selector leaves 5 collateral stuck

> **Vulnerability classes:** vuln/dependency/unsafe-external-call · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55110-c-01-incorrect-interface-used-for-gauge-contract-in-staker-p.md -->
<!-- date: 2025-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Roots Staker |
| **Finding** | Pashov C-01, AuditVault 55110 |
| **Vulnerable code** | `gauge.getReward(address(this))` against a vault whose function is `getReward(address, address)` |
| **Harm** | 5 collateral stays in the staker. Withdraw reverts. |
| **Chain** | local synthetic |

## TL;DR

`_fetchRewards` calls `IGauge.getReward(address)`. The reward vault implements `getReward(address account, address recipient)`. The selector does not match, so the call reverts. `withdraw` fetches rewards before it transfers the stake, so the user's 5 collateral cannot leave the staker. Calling `getReward(account, recipient)` succeeds, and the fixed withdraw pays the user the 5 stake plus the 5 reward.

## The vulnerable code

```solidity
function _fetchRewards() internal {
    // @> VULN: RewardVault.getReward takes (account, recipient). This selector does not exist.
    gauge.getReward(address(this));
}
```

The fix is `gauge.getReward(address(this), address(this))`.

## Root cause

The interface was copied from a gauge. The deployed reward vault is Bera's RewardVault, whose `getReward` takes the account and the recipient. A one-argument call hits no function and reverts. Every action that updates rewards, including withdraw, reverts with it.

## Preconditions

The staker holds 5 of the user's collateral. The gauge address is a RewardVault that only implements the two-argument `getReward`. The user calls withdraw.

## Attack walkthrough

1. 5 collateral is minted to the staker and recorded as locked.
2. `withdraw` calls `_fetchRewards`.
3. `getReward(address)` reverts. The stake is not transferred.
4. The staker still holds 5. The user holds 0.

The control calls `getReward(account, recipient)` and then transfers the stake. The user receives 10: the 5 stake and the 5 reward.

## Diagrams

```mermaid
flowchart TD
    A["Staker holds 5 collateral"] --> B["withdraw calls getReward with one argument"]
    B --> C["VULN: RewardVault has no such selector"]
    C --> D["Call reverts and the 5 stays"]
    D --> E["Two-arg getReward pays the user"]
```

## Impact

The user cannot withdraw. 5 collateral remains in the staker.

## Remediation

Call `getReward(address account, address recipient)` with the staker as both account and recipient.

## Fix

**Call getReward with the account and the recipient.** `IGauge.getReward` takes `(account, recipient)`, and `_fetchRewards` calls `gauge.getReward(address(this), address(this))`. That is the only change: the storage layout and `Staker`'s external functions stay as they are.

```diff
 interface IGauge {
-    function getReward(address account) external returns (uint256);
+    function getReward(address account, address recipient) external returns (uint256);
 }

     function _fetchRewards() internal {
-        // @> VULN: RewardVault.getReward takes (account, recipient). This selector does not exist.
-        gauge.getReward(address(this));
+        // FIX: RewardVault.getReward takes (account, recipient). Both are this staker.
+        gauge.getReward(address(this), address(this));
     }
```

**Why it stops the exploit.** `run()` mints 5 collateral to the staker and calls `withdraw`. On the original code the one-argument selector reverts, `withdrew` stays false, and the staker still holds 5. With the two-argument call the vault pays its 5 reward to the staker and `withdraw` sends the recorded 5 stake onward, so `withdrew` is true. `run()` then hits `require(withdrew == false, "withdraw should revert")`. That revert rolls the call back: the staker's collateral balance is 0. Calling `withdraw` on the same funding, without that check, pays the user 5 and leaves the 5 reward on the staker.

**Provenance.** Pashov C-01 recommends `gauge.getReward(address(this), address(this))` ([Roots security review, 2025-02-09](https://github.com/pashov/audits/blob/master/team/md/Roots-security-review_2025-02-09.md)). The report names fixes-review commit `ce3f41d9d96211fdcd6fb4a68510fa8195c90637` on `roots-fi/roots-core`. That repository is not public, and the finding text has no separate resolution note, so this patch follows the recommendation. `IGauge` is updated to the two-argument signature so the call compiles. In this reduction the reward is the same collateral token, so the 5 reward is credited to the staker and `withdraw` sends only `locked` (the 5 stake) to the user. `withdrawFixed` is unchanged.

**Verified with Foundry.** The patched copy is
[patch/src/test/55110-c-01-incorrect-interface-used-for-gauge-contract-in-staker-p.sol](patch/src/test/55110-c-01-incorrect-interface-used-for-gauge-contract-in-staker-p.sol);
[test/55110-c-01-incorrect-interface-used-for-gauge-contract-in-staker-p_patch.sol](test/55110-c-01-incorrect-interface-used-for-gauge-contract-in-staker-p_patch.sol)
runs the same `Exploit` against it.

```bash
cd 55110-c-01-incorrect-interface-used-for-gauge-contract-in-staker-p_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_wrong_selector_leaves_5_stuck` (control, original code) | PASS: `stuck` 5e18, `paid` 0, `withdrew` false |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdraw should revert`; staker balance 0 after rollback; a direct `withdraw` of the same funding pays the user 5e18 and leaves 5e18 on the staker |
| `test_patched_withdrawPaysRecordedStake` (functionality) | PASS: deposits of 3e18 and 4e18, `withdraw` pays 7e18 and leaves the 5e18 reward on the staker |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed staker. "Go to the fix" stops on `gauge.getReward(address(this), address(this))`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55110-c-01-incorrect-interface-used-for-gauge-contract-in-staker-p.md
- Pashov report (Roots, 2025-02-09): https://github.com/pashov/audits/blob/master/team/md/Roots-security-review_2025-02-09.md
- RewardVault selector: https://docs.berachain.com/developers/contracts/reward-vault (`getReward(address account, address recipient)`).

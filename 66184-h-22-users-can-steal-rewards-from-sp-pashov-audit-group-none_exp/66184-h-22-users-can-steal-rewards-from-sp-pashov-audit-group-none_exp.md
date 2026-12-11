# Regnum Aurum: two partial withdraws pay 200 RAAC against a 150 entitlement

> **Vulnerability classes:** `vuln/logic/reward-calculation` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66184-h-22-users-can-steal-rewards-from-sp-pashov-audit-group-none.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 50 RAAC taken from the other LP. The attacker receives 200 of 300 RAAC on a 150 deposit |
| **Vulnerable contract** | `StablePool.calculateRaacRewards` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Withdraw pays `balance * deposit / supply` and never records the claim |

## TL;DR

The stable pool pays RAAC as `raac.balanceOf(pool) * userDeposit / deToken.totalSupply` and does not store what the user already took. An attacker with 150 of 300 deToken withdraws 75, receives the full 150 RAAC entitlement, then withdraws the other 75 and receives another 50. The other LP, still holding 150 deToken, is left with 100 RAAC. A reward-per-token index pays the same attacker 150 across both withdraws.

## Background

Pashov Audit Group's May 2025 Regnum Aurum review, H-22. Users deposit RToken one-for-one for deToken. `withdraw` calls `calculateRaacRewards` and transfers that amount, then burns deToken, without a claimed-reward checkpoint.

## The vulnerable code

```solidity
uint256 totalRewards = raacToken.balanceOf(address(this));
// @> VULN: claimed RAAC is not recorded, so each withdraw pays totalRewards * deposit / supply again
if (totalDeposits < 1e6) return 0;

uint256 payout = (totalRewards * userDeposit) / totalDeposits;
```

The first call sees 300 RAAC, a 150 deposit, and a 300 supply, so it pays 150. After that transfer the pool holds 150 RAAC, the attacker still has 75 deposited, and supply is 225, so the second call pays 50 more.

## Root cause

Rewards are repriced from the live RAAC balance on every withdraw. Nothing subtracts the amount already transferred to that user.

## Preconditions

- The pool holds 300 RAAC and 300 deToken. The attacker and another LP each have 150.
- The attacker can call `withdraw` twice in one transaction. A 1 wei loop is the same formula. Two halves are enough to show the extra 50.

## Attack walkthrough

1. Withdraw 75 deToken. The formula pays 150 RAAC, the whole fair share, while 75 deToken remains.
2. Withdraw the other 75. The formula pays 50 RAAC from what is left.
3. The attacker holds 200 RAAC. The pool holds 100. The other LP's 150 deToken is unchanged.
4. The control records a reward-per-token index of 1e18 and pays 150 across the same two withdraws.

## Diagrams

```mermaid
flowchart TD
    A["Attacker and another LP each hold 150 deToken"] --> B["Pool holds 300 RAAC"]
    B --> C["First withdraw of 75 pays 150 RAAC"]
    C --> D["VULN prices the second withdraw on the remaining balance"]
    D --> E["Second withdraw pays another 50 RAAC"]
    E --> F["Attacker holds 200 and the other LP is left with 100"]
    B --> G["Control reward index pays 150 and leaves 150"]
```

## Impact

The other LP loses 50 RAAC of a 150 entitlement. The attacker exits with principal plus 200 RAAC. Repeating the partial withdraw drains more of the reward balance before honest depositors claim.

## Remediation

Account a reward-per-token index and store the index already paid to each user. Pay only `deposit * (index - paidIndex) / 1e18`, which is what the fixed pool does.

## Fix

**Pay RAAC from a reward-per-deToken index and record each user's claim.** The pool's empty
`_update()` hook now folds RAAC that arrived since the last update into a reward-per-deToken
index, `withdraw` stores the index each user was paid at, and `calculateRaacRewards` pays only
`deposit * (index - paidIndex) / 1e18` instead of `balance * deposit / supply`. Because rewards
still arrive as plain RAAC transfers, `accountedRaac` tracks the RAAC already folded into the
index, and `seed` (this model's deposit) checkpoints a user before the deposit changes. The new
state variables are appended after `locked`; the existing variables and functions are unchanged
apart from the new public getters.

```diff
     uint256 private locked;
+    // FIX: reward-per-deToken index, the RAAC already folded into it, and each user's checkpoint
+    uint256 public rewardPerTokenStored;
+    uint256 public accountedRaac;
+    mapping(address => uint256) public rewardPerTokenPaid;
+    mapping(address => uint256) public rewards;
 
     function seed(address user, uint256 amount) external {
+        _update(); // FIX: checkpoint the user's accrued RAAC before the deposit changes
+        rewards[user] = calculateRaacRewards(user);
+        rewardPerTokenPaid[user] = rewardPerTokenStored;
         userDeposits[user] = amount;
         deToken.mint(user, amount);
     }
 
-    function _update() internal {}
+    function _update() internal {
+        // FIX: fold RAAC that arrived since the last update into the index
+        uint256 index = _rewardPerToken();
+        if (index != rewardPerTokenStored) {
+            rewardPerTokenStored = index;
+            accountedRaac = raacToken.balanceOf(address(this));
+        }
+    }
 
+    function _rewardPerToken() internal view returns (uint256 index) {
+        index = rewardPerTokenStored;
+        uint256 totalDeposits = deToken.totalSupply();
+        uint256 totalRewards = raacToken.balanceOf(address(this));
+        if (totalDeposits >= 1e6 && totalRewards > accountedRaac) {
+            index += ((totalRewards - accountedRaac) * 1e18) / totalDeposits;
+        }
+    }
+
         uint256 raacRewards = calculateRaacRewards(msg.sender);
+        rewardPerTokenPaid[msg.sender] = rewardPerTokenStored; // FIX: record the claim
+        delete rewards[msg.sender];
         if (userDeposits[msg.sender] < rcrvUSDAmount) revert InsufficientBalance();
 ...
         if (raacRewards > 0) {
+            accountedRaac -= raacRewards;
             safeTransfer(raacToken, msg.sender, raacRewards);
         }
 
     function calculateRaacRewards(address user) public view returns (uint256) {
         uint256 userDeposit = userDeposits[user];
-        uint256 totalDeposits = deToken.totalSupply();
-
-        uint256 totalRewards = raacToken.balanceOf(address(this));
-        // @> VULN: claimed RAAC is not recorded, so each withdraw pays totalRewards * deposit / supply again
-        if (totalDeposits < 1e6) return 0;
-
-        uint256 payout = (totalRewards * userDeposit) / totalDeposits;
+        // FIX: pay only the growth of the reward-per-deToken index since the user's last claim,
+        // not totalRewards * deposit / supply of whatever RAAC is still in the pool
+        uint256 payout = rewards[user] + (userDeposit * (_rewardPerToken() - rewardPerTokenPaid[user])) / 1e18;
         return payout;
     }
```

**Why it stops the exploit.** The first half withdraw folds the pool's 300 RAAC into the index
(`300e18 * 1e18 / 300e18` = 1e18 per deToken) and pays the attacker's 150 deposit its fair
150 RAAC, as before; the claim is then recorded at index 1e18. No RAAC arrives before the second
half withdraw, so the index is still 1e18 and the attacker's remaining 75 deToken earns
`75e18 * 0 / 1e18` = 0 RAAC, where the original formula paid `150 * 75 / 225` = 50. The
attacker therefore holds 150 RAAC, not 200, the exploit's own check
`require(raacTaken == 200 ether, "second withdraw steals another 50")` reverts, and the whole run
is rolled back with all 300 RAAC still in the pool. Replaying the two withdraws without that
check leaves the other LP's 150 RAAC in the pool, and that LP's withdraw pays it in full.

**Provenance.** This is Pashov Audit Group's recommendation for H-22 ("calculate the reward per
de token and record the claimed reward"). The linked report
(`team/md/RegnumAurum-security-review_2025-05-06.md` in pashov/audits) is no longer in that
repository and the Regnum Aurum contracts repository is private, so no fix commit or response
could be checked. A later public RAAC codebase
([GuardianOrg/RAAC-Core-Contracts-Bounty-Contest](https://github.com/GuardianOrg/RAAC-Core-Contracts-Bounty-Contest/blob/main/contracts/core/pools/StabilityPool/StabilityPool.sol))
no longer pays RAAC from the stability pool at all; that is a redesign rather than a patch of this
function. The index here is driven by the pool's RAAC balance (with `accountedRaac`) because that is
how rewards reach this pool; the PoC's `StablePoolFixed` control instead sets the index by hand.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66184-h-22-users-can-steal-rewards-from-sp-pashov-audit-group-none.sol](patch/src/test/66184-h-22-users-can-steal-rewards-from-sp-pashov-audit-group-none.sol);
[test/66184-h-22-users-can-steal-rewards-from-sp-pashov-audit-group-none_patch.sol](test/66184-h-22-users-can-steal-rewards-from-sp-pashov-audit-group-none_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_two_withdraws_take_200_raac` (control, original code) | PASS: attacker takes 200 RAAC, 100 left for the other LP |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `second withdraw steals another 50` and the pool keeps 300 RAAC; replaying the two withdraws pays 150 then 0, leaves 150, and the other LP's withdraw pays it 150 |
| `test_patched_rewardsSplitByShareOverTime` (functionality) | PASS: 400 RAAC split 100/300 by deposit (alice paid exactly 100 across two half withdraws); a late depositor gets 0 of past rewards; a further 200 RAAC splits 150/50 between 300 and 100 deposits; all 600 RAAC distributed |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the payout line in the second
withdraw, where the index has not moved since the first claim and the payout is 0.

## How to reproduce

```bash
cd 66184-h-22-users-can-steal-rewards-from-sp-pashov-audit-group-none_exp
forge test -vv
```

`test_exploit_two_withdraws_take_200_raac` asserts 200 RAAC taken and 100 left. `test_control_recorded_reward_pays_150` asserts the index pays 150. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66184-h-22-users-can-steal-rewards-from-sp-pashov-audit-group-none.md
- Pashov review: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md

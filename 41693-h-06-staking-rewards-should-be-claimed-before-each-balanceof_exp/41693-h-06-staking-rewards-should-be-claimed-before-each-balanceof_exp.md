# DYAD — withdrawing before the reward claim pays 0 instead of 1,000 KEROSENE

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41693-h-06-staking-rewards-should-be-claimed-before-each-balanceof.md -->
<!-- date: 2024-10 -->

## Key info

| | |
|---|---|
| **Protocol** | DYAD |
| **Finding** | Pashov DYAD security review H-06, AuditVault 41693 |
| **Vulnerable code** | `UniswapV3Staking._calculateRewards` |
| **Harm** | Staker is paid 0 instead of 1,000 KEROSENE |
| **Chain** | local synthetic |

## TL;DR

Staking rewards are `timeDiff * rewardsRate * liquidity * balanceOfNote`. Nothing claims before `balanceOfNote` changes. The note held 1,000e18 XP for the elapsed second. `withdrawKerosene` sets that XP to 0, and the later claim multiplies the whole second by 0. The staker receives 0 KEROSENE. The fair amount, at the old XP, is 1,000.

## The vulnerable code

```solidity
function _calculateRewards(uint256 noteId, StakeInfo storage stakeInfo) internal view returns (uint256) {
    uint256 timeDiff = block.timestamp - stakeInfo.lastRewardTime;

    // @> VULN: live balanceOfNote. A withdraw that skipped claimRewards prices the whole window at the new XP.
    uint256 xp = dyadXP.balanceOfNote(noteId);

    return timeDiff * rewardsRate * stakeInfo.liquidity * xp;
}
```

`withdrawKerosene` writes `noteXp` to 0 and does not call `claimRewards`. The note was staked at timestamp 0. This block's timestamp is 1, so `timeDiff` is 1. `rewardsRate` and `liquidity` are both 1.

At the old XP the product is `1 * 1 * 1 * 1000e18 = 1000e18`. After the withdraw the product is 0.

The control calls `claimRewards` while `balanceOfNote` is still 1000e18. The staker receives 1,000 KEROSENE. The withdraw happens only after that.

## Root cause

The reward formula reads the current XP, not the XP that was in force since `lastRewardTime`. Deposit, withdraw, mint, burn, and liquidate all change `balanceOfNote` and none of them claim first. A decrease prices the entire elapsed window at the smaller balance, so the staker is underpaid. An increase would overpay. This reproduction is the decrease: the user loses 1,000 KEROSENE.

## Preconditions

The note is staked, `lastRewardTime` is in the past, and `balanceOfNote` is non-zero. A later call reduces that balance before `claimRewards`. Here the note was staked at timestamp 0 and the call runs at timestamp 1, so exactly one second of rewards is at stake. No warp is used inside `run()`.

## Attack walkthrough

1. `balanceOfNote(1)` is 1000e18. The fair reward for the elapsed second is 1,000 KEROSENE.
2. `withdrawKerosene` sets the note's XP to 0. It does not claim.
3. `claimRewards` calls `_calculateRewards`. The live XP is 0.
4. The return is `1 * 1 * 1 * 0 = 0`. The transfer is skipped.
5. The staker's KEROSENE balance stays 0. The reward holder still has the 1,000. The staker lost 1,000 KEROSENE.

The control claims first. `claimRewards` pays 1,000 KEROSENE to the staker, the holder's balance goes to 0, and only then does the withdraw zero the XP.

## Diagrams

```mermaid
flowchart TD
    A["Note holds 1000e18 XP for 1 second"] --> B["Fair reward is 1000 KEROSENE"]
    B --> C["withdrawKerosene sets XP to 0"]
    C --> D["No claim runs before the balance change"]
    D --> E["VULN: reward uses the live XP of 0"]
    E --> F["Formula returns 0 instead of 1000"]
    F --> G["Staker is paid 0"]
    G --> H["1000 KEROSENE stays in the reward holder"]
```

## Impact

The staker loses 1,000 KEROSENE that had already accrued at the old XP. The tokens stay in the reward holder because the claim transfers nothing. Any later balance decrease, including withdraw, burn, and the liquidated note's debt change, repeats the same underpayment for whatever time has elapsed.

## Remediation

Call `claimRewards` for every staked note before `deposit`, `withdraw`, `mintDyad`, `burnDyad`, or `liquidate` changes `balanceOfNote`. The window is then closed at the old XP, and the next window starts at the new one.

## Fix

**Claim accrued staking rewards before `balanceOfNote` changes.** `withdrawKerosene` claims a staked note and pays the caller before it writes that note's XP to 0. The reward formula, the storage that already existed, and the `claimRewards` signature are unchanged. `setNote` stays the fixture that sets the starting XP.

```diff
 contract DyadXP {
     mapping(uint256 => uint256) public noteXp;
+    UniswapV3Staking public staking;

     function setNote(uint256 noteId, uint256 xp) external {
         noteXp[noteId] = xp;
     }

-    /// Balance-changing path. Does not claim staking rewards first.
+    /// Bound by UniswapV3Staking's constructor. One staking contract per XP.
+    function setStaking(UniswapV3Staking next) external {
+        require(msg.sender == address(next), "not staking");
+        require(address(staking) == address(0), "staking set");
+        staking = next;
+    }
+
+    /// Claims accrued rewards for a staked note, then changes balanceOfNote.
     function withdrawKerosene(uint256 noteId) external {
+        UniswapV3Staking s = staking;
+        if (address(s) != address(0)) {
+            (,, bool isStaked) = s.stakes(noteId);
+            if (isStaked) {
+                uint256 paid = s.claimRewards(noteId);
+                if (paid > 0) s.rewardsToken().transfer(msg.sender, paid);
+            }
+        }
         noteXp[noteId] = 0;
     }

     constructor(DyadXP _xp, RewardToken _rewards, address _holder, uint256 _rate) {
         dyadXP = _xp;
         rewardsToken = _rewards;
         rewardsTokenHolder = _holder;
         rewardsRate = _rate;
+        _xp.setStaking(this);
     }
```

**Why it stops the exploit.** `Exploit.run` moves 1,000 KEROSENE to the holder, approves the staking contract, then calls `withdrawKerosene`. The claim runs while `balanceOfNote` is still 1,000e18, so the product is `1 * 1 * 1 * 1000e18`. The staker's balance is 1,000 KEROSENE. `require(userBalance == 0)` reverts with `user received 0`, and the revert rolls the call back. The note's XP stays 1,000e18 and `lastRewardTime` stays 0. Claiming after that failed call still pays 1,000 KEROSENE.

**Provenance.** This is the recommendation in Pashov H-06 ([Dyad security review](https://github.com/pashov/audits/blob/master/team/md/Dyad-security-review.md)): call `claimRewards` for a staked note before `deposit`, `withdraw`, `mintDyad`, `burnDyad`, or `liquidate` changes `balanceOfNote`. The fixes-review tree [`fe10994`](https://github.com/DyadStablecoin/contracts/tree/fe10994f7ba9477ca464c5ec286f99eaea1dc18c) does not add that call. This reduction's only balance-changing path is `withdrawKerosene`. `claimRewards` pays `msg.sender`, so a claim made by `DyadXP` would leave the KEROSENE on `DyadXP`; the patch forwards that payout to the withdraw caller. This model has no note owner, and direct `claimRewards` was already permissionless. `UniswapV3Staking` registers itself in its constructor, so `Exploit` is unchanged. `setNote` is the setup fixture and does not claim.

**Verified with Foundry.** The patched copy is [patch/src/test/41693-h-06-staking-rewards-should-be-claimed-before-each-balanceof.sol](patch/src/test/41693-h-06-staking-rewards-should-be-claimed-before-each-balanceof.sol). [test/41693-h-06-staking-rewards-should-be-claimed-before-each-balanceof_patch.sol](test/41693-h-06-staking-rewards-should-be-claimed-before-each-balanceof_patch.sol) runs the same `Exploit` against it.

```bash
cd 41693-h-06-staking-rewards-should-be-claimed-before-each-balanceof_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_withdraw_before_claim_pays_0_instead_of_1000` (control, original code) | PASS: claim pays 0, fair reward is 1,000e18, staker balance 0, holder keeps 1,000e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `user received 0`; XP stays 1,000e18 and `lastRewardTime` stays 0; a later claim pays 1,000e18 |
| `test_patched_withdrawClaimsAccruedRewards` (functionality) | PASS: withdraw pays 1,000e18 then zeros XP; three later seconds at 500e18 XP pay 1,500e18 |
| `test_patched_directClaimStillPays` (functionality) | PASS: a direct claim pays 1,000e18, and the withdraw after it adds nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed withdraw. "Go to the fix" stops on the `claimRewards` call inside `withdrawKerosene`, which runs while the note's XP is still 1,000e18.

## How to reproduce

```bash
cd 41693-h-06-staking-rewards-should-be-claimed-before-each-balanceof_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41693-h-06-staking-rewards-should-be-claimed-before-each-balanceof.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Dyad-security-review.md
- Review commit: https://github.com/DyadStablecoin/contracts/tree/973cb961198890449e0a80b4be4065dccff0abc0

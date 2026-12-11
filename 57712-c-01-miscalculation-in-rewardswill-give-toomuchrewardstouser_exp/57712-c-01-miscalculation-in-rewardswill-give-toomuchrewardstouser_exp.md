# Mystic Finance syncRewards: lastRewardAmount stores the cycle delta

> **Vulnerability classes:** vuln/logic/reward-calculation
>
> **Reproduction:** faithful local reproduction of AuditVault 57712, using the report's own 10 ether cycle numbers. `nextRewards = yieldEth - lastRewardAmount`, then `lastRewardAmount` is set to `nextRewards` instead of cumulative yield.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57712-c-01-miscalculation-in-rewardswill-give-toomuchrewardstouser.md -->
<!-- date: 2025-02 -->

## Root cause

`lastRewardAmount` is supposed to track cumulative yield. The function stores only the latest delta. The next cycle subtracts that stale delta from a larger `yieldEth` and books too much.

```solidity
uint256 nextRewards = yieldEth - lastRewardAmount;
accountedRewards += nextRewards;
// @> VULN: lastRewardAmount stores the cycle delta, not cumulative yieldEth
lastRewardAmount = nextRewards;
accPerShare += nextRewards * 1e18 / totalShares;
```

Cycle 1: yield 10, next 10, last becomes 10. Cycle 2: yield 20, next 10, last is stored as 10 instead of 20. Cycle 3: yield 30, next is 20. Accounted rewards are 40 against 30 of real yield.

## Attack path

```mermaid
flowchart TD
    A["Two equal stakers join"] --> B["Cycle 1 sync books 10"]
    B --> C["Cycle 2 stores lastRewardAmount as 10 not 20"]
    C --> D["Cycle 3 books 20 on 10 of new yield"]
    D --> E["Books say 40 while only 30 was deposited"]
    E --> F["First withdrawer takes 20"]
    F --> G["Second staker is left with 10 and the sink records the stolen 5"]
```

## Impact

Fair shares of the 30 ether deposited are 15 and 15. The first withdrawer receives 20 ether. The other staker can withdraw only the remaining 10 ether, a 5 ether loss. That 5 ether is forwarded to the sink. The fixed `syncRewards` sets `lastRewardAmount = yieldEth`, accounts 30 ether, and pays each staker 15 ether.

## Fix

**Measure each cycle's rewards against the cumulative total already booked.** In `syncRewards`,
`nextRewards` is now `yieldEth - accountedRewards`, the running total of everything booked so
far, instead of `yieldEth - lastRewardAmount`. `lastRewardAmount` keeps its value (the last
cycle's reward) but is no longer the baseline. One line of logic changes; the storage layout and
the interface are as before.

```diff
     function syncRewards() external {
         uint256 yieldEth = yieldToken.balanceOf(address(this));
-        uint256 nextRewards = yieldEth - lastRewardAmount;
+        uint256 nextRewards = yieldEth - accountedRewards; // FIX: subtract the cumulative total already booked
         accountedRewards += nextRewards;
         if (totalShares > 0 && nextRewards > 0) {
             accPerShare += nextRewards * 1e18 / totalShares;
         }
-        // @> VULN: lastRewardAmount stores the cycle delta, not cumulative yieldEth
+        // lastRewardAmount is the last cycle's reward only; it is no longer the baseline
         lastRewardAmount = nextRewards;
     }
```

**Why it stops the exploit.** The over-booking comes from cycle 3 subtracting the previous
cycle's 10 YLD delta from a cumulative 30 YLD and booking 20. With the fix each cycle subtracts
the 10, then 20, already booked, so every cycle books exactly the 10 YLD that arrived and the
books say 30 YLD for 30 deposited. The run's check that cycle 3 booked the inflated 20
(`require(lastAfterCycle3 == 20 ether, "c3 inflated")`) reverts, the whole run is rolled back and
the sink holds 0 YLD. Replaying the same steps on the patched vault without the exploit's checks,
the first withdrawer is paid 15 YLD and the other staker 15 YLD, and the vault ends empty.

**Provenance.** Kann's report gives no recommendation; the team response is "Fixed." Mystic's
repository still quotes the audited code in its README (`nextRewards = yieldEth - lastRewardAmount`,
then `lastRewardAmount = nextRewards`). The shipped
[`stPlumeRewardsLegacy.syncRewards`](https://github.com/plumenetwork/mystic-liquid-staking-contracts/blob/b5b4fa5b63d4c0bae9031eaac5b3fcc88292191c/src/stPlumeRewardsLegacy.sol#L162-L181)
subtracts a separate cumulative counter instead (`nextRewards = yieldEth - rewardsEth;
rewardsEth += nextRewards;`) and still stores `lastRewardAmount = nextRewards`. In this PoC
`accountedRewards` is that cumulative counter, so the patch changes only what is subtracted. The
repository is a single squashed commit, so there is no separate fix commit to link. The
`RewardsVaultFixed` control contract in the PoC (and the Impact section above) uses the other
equivalent bookkeeping, `lastRewardAmount = yieldEth`; the patch follows the protocol's shipped
version.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57712-c-01-miscalculation-in-rewardswill-give-toomuchrewardstouser.sol](patch/src/test/57712-c-01-miscalculation-in-rewardswill-give-toomuchrewardstouser.sol);
[test/57712-c-01-miscalculation-in-rewardswill-give-toomuchrewardstouser_patch.sol](test/57712-c-01-miscalculation-in-rewardswill-give-toomuchrewardstouser_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_cycle3_pays_the_first_withdrawer_double` (control, original code) | PASS: 40 YLD booked on 30 deposited; first withdrawer paid 20, second 10; 5 YLD to the sink |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `c3 inflated`; sink holds 0 YLD; the same steps then book 30 YLD and pay 15 and 15 |
| `test_patched_unevenCyclesSplitExactly` (functionality) | PASS: cycles of 6, 0, 9 and 15 YLD book exactly 30 YLD; three stakers are paid 10 YLD each and the vault ends empty |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vault. "Go to the fix" stops on cycle 3's `nextRewards` line, which now
books 10 YLD instead of 20.

## PoC

```bash
cd 57712-c-01-miscalculation-in-rewardswill-give-toomuchrewardstouser_exp
forge test -vv
```

## Sources

- AuditVault finding 57712
- Kann, Mystic Finance: https://github.com/Kann-Audits/Kann-Audits/blob/main/reports/md-format/private-audits-reports/Mystic%20Finance.md

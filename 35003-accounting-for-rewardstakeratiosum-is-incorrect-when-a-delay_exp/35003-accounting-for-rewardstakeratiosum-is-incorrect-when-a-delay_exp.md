# Casimir: an unclaimed delayed balance is counted twice in rewardStakeRatioSum

> **Vulnerability classes:** vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35003-accounting-for-rewardstakeratiosum-is-incorrect-when-a-delay.md -->
<!-- date: 2024-07 -->

## Key info

| | |
|---|---|
| **Protocol** | Casimir |
| **Finding** | Cyfrin Casimir v2.0, AuditVault 35003 |
| **Vulnerable code** | `CasimirManager.finalizeReport` rewardStakeRatioSum update |
| **Harm** | A 32 ETH stake unstakes `32200312500000000000` wei instead of the fair `32100000000000000000` |
| **Chain** | local synthetic |

## TL;DR

The report accounting assumes a swept reward is claimed before the next report. It is not. The first report sees 32.105 ETH on the beacon and adds a 0.1 ETH gain to `rewardStakeRatioSum`. The reward is then swept into the EigenPod. The second report subtracts that sweep from the balance tracker and sets `latestActiveRewards` to `rewards - swept`, which is 0, while the 0.105 ETH is still sitting unclaimed. The third report, with no new reward, sees the same 0.105 ETH and increases the ratio again.

A 32 ETH deposit then unstakes `32200312500000000000` wei (32.2003125 ETH). The fair payout, counting the 0.1 ETH gain once, is `32100000000000000000` wei (32.1 ETH). The extra is `100312500000000000` wei.

The control stores `latestActiveRewards = rewards` until the swept balance is claimed. The third report's change is 0. The payout is 32.1 ETH.

## The vulnerable code

Fee is 1/21 of the gross reward, so 0.105 ETH becomes a 0.1 ETH gain. `PRINCIPAL` is 32 ETH.

```solidity
uint256 rewards = reportSweptBalance + reportActiveBalance - PRINCIPAL;
if (rewards > latestActiveRewards) {
    uint256 gainAfterFee = (rewards - latestActiveRewards) * 20 / 21;
    uint256 bump = rewardStakeRatioSum * gainAfterFee / latestActiveBalanceAfterFee;
    // @> VULN: an unclaimed delayed balance is added into rewardStakeRatioSum again
    rewardStakeRatioSum = rewardStakeRatioSum + bump;
}
latestActiveRewards = rewards - reportSweptBalance;
```

The last assignment is what lets the next report treat the unclaimed sweep as new. The control keeps the unclaimed reward in `latestActiveRewards`:

```solidity
latestActiveRewards = rewards;
```

## Root cause

`rewardStakeRatioSum` is increased whenever `rewards` exceeds `latestActiveRewards`. Zeroing `latestActiveRewards` while `reportSweptBalance` still holds the reward makes the same balance pass that test on the next report. The balance tracker itself nets back to 32 ETH. Only the ratio, which prices user shares, keeps the second gain.

## Preconditions

One validator's 32 ETH is the stake base. A 0.105 ETH beacon reward is reported, then swept, and is not claimed before the following report. The user's shares are the full 32 ETH. No time change is required. The three reports are three calls in one transaction. The pool holds 33 ETH so the inflated transfer can settle. The extra wei comes out of that reserve.

## Attack walkthrough

1. Open the stake. Balance after fees is 32 ETH. The ratio sum is `1e18`.
2. Report active balance 32.105 ETH and swept balance 0. Gain after the 1/21 fee is 0.1 ETH. The ratio becomes `1003125000000000000`. `latestActiveRewards` becomes 0.105 ETH. The balance tracker becomes 32.1 ETH.
3. Report active balance 32 ETH and swept balance 0.105 ETH. Change is 0, so the ratio stays. The sweep subtracts 0.1 ETH from the balance tracker, back to 32 ETH. `latestActiveRewards` becomes 0.
4. Report the same 32 ETH and 0.105 ETH again. Change is 0.105 ETH. The ratio becomes `1006259765625000000`. The balance tracker ends at 32 ETH again.
5. `previewUnstake(32 ETH)` is `32200312500000000000` wei. `fairPayout` is `32100000000000000000` wei. `unstake` transfers the larger amount.

The control runs the same three reports and previews `32100000000000000000` wei. Its `latestActiveRewards` is still 0.105 ETH, so the third report does not bump the ratio.

## Diagrams

```mermaid
flowchart TD
    A["32 ETH stake, ratio sum is 1e18"] --> B["Report 0.105 ETH on the beacon"]
    B --> C["Ratio becomes 1003125000000000000"]
    C --> D["Sweep 0.105 ETH and set latestActiveRewards to 0"]
    D --> E["VULN: the same unclaimed 0.105 ETH is reported again"]
    E --> F["Ratio becomes 1006259765625000000"]
    F --> G["Unstake pays 32200312500000000000 wei"]
    G --> H["Fair one-count payout is 32100000000000000000 wei"]
```

## Impact

The user's stake is priced above the reward the protocol actually earned. Unstaking 32 ETH pays `32200312500000000000` wei instead of `32100000000000000000` wei. The difference, `100312500000000000` wei, is taken from other stake in the pool. Repeating the report while the sweep stays unclaimed increases the ratio again.

## Remediation

Do not clear `latestActiveRewards` by subtracting a swept balance that is still unclaimed. Leave `latestActiveRewards` equal to `rewards` until that balance is claimed, so a later report with the same sweep has a change of 0. Count the delayed balance in `rewardStakeRatioSum` once.

## Fix

**Count a swept balance only in the report that first sees it.** `finalizeReport` remembers the
EigenPod balance it has already counted in a new `accountedSweptBalance`, appended after the last
state variable, and treats only growth of `reportSweptBalance` over it as new; when a claim lowers
the swept balance, nothing is new and the counted balance follows it down. No other state
variable moves and no existing function changes its signature; the only addition is the public
getter of the new variable.

```diff
     uint256 public userShares;
+    uint256 public accountedSweptBalance; // FIX: swept balance an earlier report already counted, still unclaimed
 
     function finalizeReport() external {
-        uint256 rewards = reportSweptBalance + reportActiveBalance - PRINCIPAL;
+        uint256 newlySwept = reportSweptBalance > accountedSweptBalance ? reportSweptBalance - accountedSweptBalance : 0; // FIX: only pod growth since the last report is new; a claim adds nothing
+        uint256 rewards = newlySwept + reportActiveBalance - PRINCIPAL;
         if (rewards > latestActiveRewards) {
             uint256 change = rewards - latestActiveRewards;
             uint256 gainAfterFee = change * 20 / 21;
             uint256 bump = rewardStakeRatioSum * gainAfterFee / latestActiveBalanceAfterFee;
-            // @> VULN: an unclaimed delayed balance is added into rewardStakeRatioSum again
+            // FIX: a delayed balance reaches rewardStakeRatioSum once, in the report that first sees it
             rewardStakeRatioSum = rewardStakeRatioSum + bump;
             latestActiveBalanceAfterFee += gainAfterFee;
         }
-        if (reportSweptBalance > 0) {
-            uint256 sweptAfterFee = reportSweptBalance * 20 / 21;
+        if (newlySwept > 0) {
+            uint256 sweptAfterFee = newlySwept * 20 / 21;
             latestActiveBalanceAfterFee -= sweptAfterFee;
         }
-        latestActiveRewards = rewards - reportSweptBalance;
+        latestActiveRewards = rewards - newlySwept;
+        accountedSweptBalance = reportSweptBalance; // FIX: the pod balance counted so far; after a claim it drops with it
     }
```

**Why it stops the exploit.** The overpay comes from the third report, which sees the same
unclaimed 0.105 ETH in the EigenPod and treats it as a new reward. With the fix, the second report
records `accountedSweptBalance = 0.105 ETH`; on the third report the swept balance has not grown,
so `newlySwept` is 0, `rewards` is 0 and the ratio stays at `1003125000000000000`. `previewUnstake(32 ETH)` is the fair
`32100000000000000000` wei, the PoC's `require(paid == PAID)` reverts with `paid`, and the
unstake transfer is rolled back: the pool keeps its 33 ETH. Run outside the reverting check, the
patched manager pays exactly 32.1 ETH.

**Provenance.** Cyfrin recommended that the delayed effective balance and delayed rewards be
accounted for only once across reports. Casimir answered "Fixed in eb31b43", but the
`casimirlabs/casimir-contracts` repository and that commit are not public (GitHub returns 404),
so the shipped code could not be read; this implementation is ours. The Remediation above and the
PoC's `CasimirManagerFixed` control (`latestActiveRewards = rewards`) stop the ratio recount but
still subtract the same sweep from `latestActiveBalanceAfterFee` on every report, which leaves it
at 31.9 ETH after the third report of this run. The patch tracks the counted sweep instead, so
both the ratio and the balance tracker see it once. The PoC's manager has no claim function and
reports one swept balance, so a claim shows up only as that balance falling: the patch then counts
nothing new and resets its baseline (a subtraction without that check would underflow and block
every later report). A claim and a fresh sweep inside the same report interval cannot be told
apart from one number; any later growth is still counted. A production fix would track claims
explicitly.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35003-accounting-for-rewardstakeratiosum-is-incorrect-when-a-delay.sol](patch/src/test/35003-accounting-for-rewardstakeratiosum-is-incorrect-when-a-delay.sol);
[test/35003-accounting-for-rewardstakeratiosum-is-incorrect-when-a-delay_patch.sol](test/35003-accounting-for-rewardstakeratiosum-is-incorrect-when-a-delay_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_delayed_balance_overpays_unstake` (control, original code) | PASS: unstake pays `32200312500000000000` wei, `100312500000000000` above the fair 32.1 ETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `paid`; pool keeps 33 ETH; replayed reports leave the ratio at `1003125000000000000` and the tracker at 32 ETH; unstake pays `32100000000000000000` wei |
| `test_patched_newRewardsStillCountedOnce` (functionality) | PASS: a new 0.042 ETH beacon reward during an unclaimed sweep is still counted, both sweeps leave the tracker once, unstake pays `32140125000000000000` wei |
| `test_patched_claimThenNewRewardCountedOnce` (functionality) | PASS: claiming the counted 0.105 ETH sweep (swept balance back to 0) finalizes and leaves the ratio at `1003125000000000000` and the tracker at 32 ETH; a fresh 0.042 ETH reward and its sweep are each counted once, unstake pays `32140125000000000000` wei |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the third report, where the
unclaimed sweep counts as nothing new.

## How to reproduce

```bash
cd 35003-accounting-for-rewardstakeratiosum-is-incorrect-when-a-delay_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/35003-accounting-for-rewardstakeratiosum-is-incorrect-when-a-delay.md
- Cyfrin report: https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2024-07-10-cyfrin-casimir-v2.0.md
- The report's three-report walkthrough of `rewardStakeRatioSum`, `latestActiveBalanceAfterFee`, and `latestActiveRewards`. Casimir recorded the fix in commit `eb31b4349e69eb401615e0eca253e9ab8cc0999d`.

# Olas: removing a nominee does not reduce pointsSum.slope

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/reward-calculation · vuln/logic/missing-check

> **Reproduction:** local synthetic. `removeNominee` rewrites bias and leaves the slope. One block, no warp.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/34920-h-01-pointssumslope-not-updated-after-nominee-removal-and-vo.md -->
<!-- date: 2024-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Olas |
| **Finding** | Code4rena H-01, AuditVault 34920 |
| **Vulnerable code** | `VoteWeighting.removeNominee` / `revokeRemovedNomineeVotingPower` |
| **Harm** | Remaining voting power stays 140e18. Fair power is 40e18. The removed nominee takes the 140 OLAS reward. |
| **Chain** | local synthetic |

## TL;DR

A vote of 100e18 slope for nominee A and 40e18 for nominee B makes `pointsSum.slope` 140e18. The owner removes A. `removeNominee` zeroes A's bias and rewrites `pointsSum.bias`. It does not subtract A's slope. `revokeRemovedNomineeVotingPower` clears the voter's own record and also does not subtract the slope. Remaining power is still 140e18. A's slope is still 100e18, which beats B's 40e18, so A wins the 140 OLAS pot. The fair power is 40e18 and B should win. The control subtracts the slope in `removeNominee`. Power drops to 40e18 and B is paid the 140 OLAS.

## The vulnerable code

```solidity
uint256 oldWeight = pointsWeight[nominee].bias;
uint256 oldSum = pointsSum.bias;
pointsWeight[nominee].bias = 0;
uint256 newSum = oldSum - oldWeight;
pointsSum.bias = newSum;
// @> VULN: bias was rewritten and this slope is not subtracted from pointsSum.slope
lastPower = pointsWeight[nominee].slope;

function revokeRemovedNomineeVotingPower(bytes32 nominee) external {
    require(removed[nominee], "not removed");
    votedSlope[msg.sender][nominee] = 0;
}
```

The report's vote path does `pointsSum.slope += newSlope.slope`. Neither removal nor revoke has the matching subtraction. The checkpoint used here is the single current point. The audited contract stores that point at `pointsSum[nextTime]`; the field that is left stale is the same `slope`.

## Root cause

Bias and slope are both parts of the voting-power point, and only bias is updated when a nominee is removed. Later reads of `pointsSum.slope`, including the decay inside `_getSum` once a week passes, still include the removed nominee. On this single block the slope is used directly as the remaining power and as the ranking for the reward, so the error is visible without rolling the clock.

## Preconditions

The caller of `removeNominee` is the owner. Nominee A has been voted 100e18 slope. Nominee B has been voted 40e18. The reward contract holds 140 OLAS. A is removed and the voter revokes. No week boundary is crossed. `run()` does not warp.

## Attack walkthrough

1. Vote A 100e18 and B 40e18. `pointsSum.slope` is 140e18.
2. `removeNominee(A)` sets A's bias to 0 and sets `pointsSum.bias` to the sum minus A's bias. A's slope and `pointsSum.slope` stay.
3. Revoke sets the voter's `votedSlope` for A to 0. The checkpoint slope is still 140e18. Fair power is B's 40e18.
4. Payout ranks by slope. 100e18 > 40e18, so A wins. The 140 OLAS pot is transferred to A's payee. B is paid 0.

The control subtracts A's slope inside `removeNominee` and zeroes A's slope. `pointsSum.slope` is 40e18. B wins and receives the 140 OLAS. A is paid 0.

## Diagrams

```mermaid
flowchart TD
    A["A is voted 100e18 and B is voted 40e18"] --> B["pointsSum.slope is 140e18"]
    B --> C["Owner removes A and the voter revokes"]
    C --> D["VULN: bias is rewritten and the slope is not reduced"]
    D --> E["Remaining power stays 140e18. Fair power is 40e18"]
    E --> F["A still beats B and takes the 140 OLAS pot"]
```

## Impact

The removed nominee still carries 100e18 of slope. Total voting power stays 140e18 instead of dropping to the honest 40e18. The reward pot of 140 OLAS is paid to the removed nominee. The honest nominee, who should have been the only remaining vote, receives nothing. The control drops the power to 40e18 and pays the honest nominee the 140 OLAS.

## Remediation

When a nominee is removed, subtract that nominee's slope from `pointsSum.slope` and set the nominee's slope to 0. Do not leave the subtraction for a later revoke. `revokeRemovedNomineeVotingPower` must not be able to change a slope that removal already cleared, and it must not be the only place the slope is reduced.

## Fix

**Subtract the removed nominee's slope from the sum in removeNominee.** `removeNominee` now also
subtracts the nominee's slope from `pointsSum.slope` and sets the nominee's slope to 0, in the same
call that already clears its bias. `revokeRemovedNomineeVotingPower`, the vote path, the payout and
the storage layout are unchanged. This is how Olas now handles removal in `removeNominee`
([autonolas-governance commit a22490e](https://github.com/valory-xyz/autonolas-governance/commit/a22490e6c6c6c5efbefd4db6e315421d82020052)).

```diff
         pointsWeight[nominee].bias = 0;
         uint256 newSum = oldSum - oldWeight;
         pointsSum.bias = newSum;
-        // @> VULN: bias was rewritten and this slope is not subtracted from pointsSum.slope
+        // FIX: the removed nominee's slope leaves pointsSum.slope too, and the nominee's slope is zeroed
         lastPower = pointsWeight[nominee].slope;
-        // FIX: pointsSum.slope -= pointsWeight[nominee].slope; pointsWeight[nominee].slope = 0;
+        pointsSum.slope -= pointsWeight[nominee].slope; pointsWeight[nominee].slope = 0;
         removed[nominee] = true;
     }
```

**Why it stops the exploit.** The run relies on the removed nominee keeping its 100e18 slope after
removal and revoke, so the sum stays at 140e18 and the removed nominee outranks the honest 40e18.
With the fix, `removeNominee` takes the sum slope from 140e18 to 40e18 and zeroes the removed
nominee's slope. The run's `require(remainingPower == BAD_SLOPE + GOOD_SLOPE)` then fails with
`slope was reduced` and the whole run is rolled back: no payout, the 140 OLAS pot stays in
`VoteWeighting`. An honest owner running the same removal gets a sum slope of 40e18, and the payout
goes to the honest nominee.

**Provenance.** Olas's first mitigation of this issue
([PR #146](https://github.com/valory-xyz/autonolas-governance/pull/146)) subtracted each voter's slope
in `revokeRemovedNomineeVotingPower`. In the mitigation review a warden pointed out that the sum
then stays wrong until every voter of the removed nominee revokes. Commit a22490e moved the
reconciliation into `removeNominee`: it captures the nominee's slope, zeroes it, subtracts it from
`pointsSum.slope`, removes the nominee's scheduled `changesSum` entries, and reduces revoke to the
voter's own bookkeeping. The patch takes the slope part of that commit. This PoC's model has no
`changesSum`, and its revoke already only clears the voter's record, so nothing else changes. Olas
uses the guarded `_maxAndSub` for the subtraction; the patch uses plain `-=`, because in this model
every vote adds the same slope to the nominee and to the sum. The Sources list below names PR #146
as the mitigation; that PR is the revoke-side fix, not the removal-side one applied here.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/34920-h-01-pointssumslope-not-updated-after-nominee-removal-and-vo.sol](patch/src/test/34920-h-01-pointssumslope-not-updated-after-nominee-removal-and-vo.sol);
[test/34920-h-01-pointssumslope-not-updated-after-nominee-removal-and-vo_patch.sol](test/34920-h-01-pointssumslope-not-updated-after-nominee-removal-and-vo_patch.sol)
runs the same `Exploit` against it.

```bash
cd 34920-h-01-pointssumslope-not-updated-after-nominee-removal-and-vo_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stale_slope_keeps_the_removed_nominee_as_winner` (control, original code) | PASS: remaining power 140e18 against a fair 40e18, 140 OLAS paid to the removed nominee |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `slope was reduced`; the 140 OLAS pot stays in `VoteWeighting`, nobody is paid |
| `test_patched_removalDropsSlopeAndHonestNomineeWins` (functionality) | PASS: after removal the sum is 40e18 bias and 40e18 slope, revoke does not subtract again, payout power 40e18 and the honest nominee gets 140 OLAS |
| `test_patched_sumCorrectWithoutRevoke` (functionality) | PASS: two voters on the removed nominee, nobody revokes, sum slope is still the honest 25e18; later votes and a late revoke keep it consistent |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `VoteWeighting`. "Go to the fix" stops on the line in `removeNominee`
that takes the slope out of the sum.

## How to reproduce

```bash
cd 34920-h-01-pointssumslope-not-updated-after-nominee-removal-and-vo_exp
forge test -vv
```

The forge log shows `remaining power: 140000000000000000000`, `fair power: 40000000000000000000`, `reward to removed: 140000000000000000000`. The control log shows `control power: 40000000000000000000` and `control paid: 140000000000000000000`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/34920-h-01-pointssumslope-not-updated-after-nominee-removal-and-vo.md
- Code4rena report: https://code4rena.com/reports/2024-05-olas
- Reviewed tree: https://github.com/code-423n4/2024-05-olas/blob/main/governance/contracts/VoteWeighting.sol
- Mitigation: https://github.com/valory-xyz/autonolas-governance/pull/146

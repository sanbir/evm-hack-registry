# Beraji KO: a second stake moves `lastPrintedAt` and wipes 1000 unclaimed aSugar

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49515-h-03-stakers-can-lose-their-earned-asugar-shieldify-none-ber.md -->
<!-- date: 2025-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Beraji KO |
| **Finding** | Shieldify H-03, AuditVault 49515 |
| **Vulnerable code** | `StakingKo.deligateStake` |
| **Harm** | A 100 stake accrues 1000 aSugar over 10 days. Staking again sets `lastPrintedAt` to the new clock and does not mint that 1000 to the staker. `fullyClaim` then pays 0. The control mints the 1000 to the staker |
| **Chain** | local synthetic |

## TL;DR

aSugar pending is `staked * (clock - lastPrintedAt) / 1 days`. The first stake of 100 at clock `1700000000` stores that stamp. Ten days later the pending amount is 1000. `deligateStake` mints only the new stake's aSugar, which is 0 here, and writes `lastPrintedAt = clock`. The 1000 is not paid to the staker. `fullyClaim` then sees a zero duration and pays 0. The control mints the pending 1000 to the staker before moving the stamp. The clock is a stored value, so `run()` does not warp.

## The vulnerable code

```solidity
uint256 lost = pending(_account);
wiped += lost;
if (lost != 0) sugar.mint(forfeit, lost);
staked[_account] += _amount;
// @> VULN: lastPrintedAt jumps to clock and the pending aSugar is not minted to the staker
lastPrintedAt[_account] = clock;
uint256 asgAmount = 0;
uint256 totalASugar = _buffAmount(asgAmount);
_mintASugar(_account, totalASugar);
```

The report's marked line is `totalASugar = _buffAmount(...)`, which is only the new stake. The stamp update is what drops the previous window. The fix mints `pending` to the staker before writing `lastPrintedAt`.

## Root cause

The accrual window is the gap since `lastPrintedAt`. A second stake replaces that stamp and mints aSugar only for the tokens in the current call. Anything accrued since the previous stamp is not minted and can no longer be claimed.

## Preconditions

The staker deposits 100, then another 100. The stored clock moves from `1700000000` to that value plus 10 days. Accrual is one-to-one with token-days, so the gap is 1000 aSugar. `run()` does not read `block.timestamp`.

## Attack walkthrough

1. Set the clock to day 0 and open a stake of 100. `lastPrintedAt` is day 0.
2. Set the clock 10 days later. Pending aSugar is 1000.
3. `deligateStake` of another 100 reads that 1000, does not mint it to the staker, and sets `lastPrintedAt` to the new clock.
4. `fullyClaim` pays 0.
5. The control does the same two stakes and the same clock gap, and mints the 1000 to the staker.

## Diagrams

```mermaid
flowchart TD
    A["Stake 100 at day 0"] --> B["Stored clock moves 10 days"]
    B --> C["Pending aSugar is 1000"]
    C --> D["Second stake reads the pending 1000"]
    D --> E["VULN: lastPrintedAt jumps to the new clock"]
    E --> F["fullyClaim pays 0"]
    F --> G["Control mints the 1000 to the staker"]
```

## Impact

The staker loses 1000 aSugar. The claim that should pay it returns 0. The same stake and the same 10 day gap on the control contract pays the staker 1000.

## Fix

**Mint the accrued aSugar to the staker before a second stake moves lastPrintedAt.**
`deligateStake` reads `pending(_account)` on the old balance and adds it to the aSugar minted to
the staker for this stake. Only then does `lastPrintedAt` move to the current clock, so the window
since the previous stamp is paid instead of dropped. The reduction's forfeit mint (which recorded
the wiped window) goes away; the storage layout and interface are unchanged, and the `wiped`
counter stays at 0.

```diff
     function deligateStake(address _account, uint256 _amount) external {
         require(_amount != 0, "amount = 0");
         require(stakingToken.transferFrom(_account, address(this), _amount), "pull");
-        uint256 lost = pending(_account);
-        wiped += lost;
-        if (lost != 0) sugar.mint(forfeit, lost);
+        // FIX: settle the aSugar accrued on the old balance since lastPrintedAt
+        uint256 accrued = pending(_account);
+        // (nothing is wiped any more: no forfeit mint)
         staked[_account] += _amount;
-        // @> VULN: lastPrintedAt jumps to clock and the pending aSugar is not minted to the staker
+        // lastPrintedAt may move now: the window up to clock is minted to the staker below
         lastPrintedAt[_account] = clock;
         uint256 asgAmount = 0;
-        uint256 totalASugar = _buffAmount(asgAmount);
+        uint256 totalASugar = _buffAmount(asgAmount) + accrued; // FIX: mint the accrued aSugar with this stake's
         _mintASugar(_account, totalASugar);
     }
```

**Why it stops the exploit.** The loss happens when the second stake overwrites `lastPrintedAt`
while 1000 aSugar (100 staked for 10 days) is still pending. With the fix that 1000 is computed
before the stamp moves and minted to the staker in the same call, so the later `fullyClaim`
correctly pays 0 and nothing is wiped. The run's check that 1000 was wiped
(`require(wiped == LOST)`) reverts with `wiped aSugar was not 1000` and the run is rolled back:
the forfeit address holds 0 aSugar. Replaying the same steps on the patched contract leaves the
staker with the full 1000.

**Provenance.** Shieldify's recommendation for H-03
([report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Beraji-KO-Security-Review.md)):
calculate the aSugar accrued from previous stakes in `deligateStake()` and mint it together with
the aSugar of the current stake. The team marked the finding Fixed, but the fix commit is not
public (the `Beraji-Labs/staking-ko` repository is not reachable on GitHub), so the patch
implements the recommendation. In the real contract the same settlement goes before
`cheque.lastPrintedAt = block.timestamp`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49515-h-03-stakers-can-lose-their-earned-asugar-shieldify-none-ber.sol](patch/src/test/49515-h-03-stakers-can-lose-their-earned-asugar-shieldify-none-ber.sol);
[test/49515-h-03-stakers-can-lose-their-earned-asugar-shieldify-none-ber_patch.sol](test/49515-h-03-stakers-can-lose-their-earned-asugar-shieldify-none-ber_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_secondStakeWipesPendingASugar` (control, original code) | PASS: 1000 aSugar wiped to the forfeit address, `fullyClaim` pays 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `wiped aSugar was not 1000`; forfeit gets 0; replayed step by step the staker receives the 1000 on the second stake and `wiped` stays 0 |
| `test_patched_restakeThenClaimPaysEveryWindow` (functionality) | PASS: 100 for 10 days then 200 for 5 days pays 1000 on the restake and 1000 on the claim, 2000 in total |
| `test_patched_sameClockRestakeMintsNothing` (functionality) | PASS: a restake with no time elapsed mints nothing extra |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed StakingKo. "Go to the fix" stops on the line that reads the accrued
1000 aSugar before `lastPrintedAt` moves; the next beat shows it minted to the staker.

## How to reproduce

```bash
cd 49515-h-03-stakers-can-lose-their-earned-asugar-shieldify-none-ber_exp
forge test -vv
```

`run()` does not warp. The wiped amount is 1000. The control staker balance is 1000.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49515-h-03-stakers-can-lose-their-earned-asugar-shieldify-none-ber.md
- Shieldify Beraji-KO review: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Beraji-KO-Security-Review.md
- Reviewed tree: https://github.com/Beraji-Labs/staking-ko/blob/290103f27365cc419fe0a934feaf5f18e6e12d3a/contracts/StakingKo.sol

# Magic Yearn MyStaking: setTimer runs before the fee divisor

> **Vulnerability classes:** vuln/logic/reward-calculation
>
> **Reproduction:** faithful local reproduction of AuditVault 57531. `stake` calls `setTimer` before `getDivisorByTime`, so a long stake is charged the maximum fee.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57531-stake-begin-time-updated-before-reward-calculation-in-mystak.md -->
<!-- date: 2022-08 -->

## Root cause

`stakeBegin` is an input to `getDivisorByTime`. `stake` writes `stakeBegin = block.timestamp` before that read, so elapsed time is zero and the divisor is the maximum-fee value.

```solidity
// @> VULN: stakeBegin is updated before getDivisorByTime prices the fee
setTimer(msg.sender);
uint256 divisor = getDivisorByTime(stakeBegin[msg.sender]);
```

A stake that began at timestamp 1, observed at timestamp 31536001, has elapsed a full year. The long-stake divisor is 100, a 10 MYR fee on 1,000 MYR. After `setTimer` the divisor is 10 and the fee is 100 MYR.

## Attack path

```mermaid
flowchart TD
    A["Seed stakeBegin at 1 and 1000 MYR pending"] --> B["Block time is one year later"]
    B --> C["stake calls setTimer first"]
    C --> D["getDivisorByTime sees elapsed zero"]
    D --> E["Fee is 100 MYR instead of 10 MYR"]
    E --> F["Staker receives 900 MYR and the sink takes 100"]
```

## Impact

The staker is overcharged 90 MYR on a 1,000 MYR reward. The fixed `stake` reads `getDivisorByTime` before `setTimer` and charges the 10 MYR long-stake fee, leaving the staker 990 MYR.

## Fix

**Price the fee from the old stakeBegin before resetting the timer.** In `stake`, the
`getDivisorByTime(stakeBegin[msg.sender])` read and the `setTimer(msg.sender)` call swap places,
so the divisor is computed from the position's real start time and the timer is reset afterwards.
Nothing else changes: the storage layout, the interface and the rest of `stake` are as before.

```diff
     function stake(uint256 addAmount) external {
-        // @> VULN: stakeBegin is updated before getDivisorByTime prices the fee
-        setTimer(msg.sender);
+        // FIX: getDivisorByTime prices the fee from the old stakeBegin; setTimer runs after
+        uint256 divisor = getDivisorByTime(stakeBegin[msg.sender]); // FIX: read before the reset
         uint256 gross = pendingReward[msg.sender];
-        uint256 divisor = getDivisorByTime(stakeBegin[msg.sender]);
+        setTimer(msg.sender); // FIX: stakeBegin is reset only after the divisor is read
         uint256 fee = gross / divisor;
         uint256 net = gross - fee;
         pendingReward[msg.sender] = 0;
```

**Why it stops the exploit.** The harm comes from `getDivisorByTime` seeing an elapsed time of
zero because `setTimer` has just overwritten `stakeBegin`. With the fix it reads the seeded
`stakeBegin` of 1, a full year before the block, so the divisor is 100 and the fee on the
1,000 MYR reward is 10 MYR, leaving the staker 990 MYR. The run's check that the 100 MYR
maximum fee was taken (`require(feeTaken == 100 ether, "max fee")`) reverts, the whole run is
rolled back and the fee sink holds 0 MYR. Re-running the same stake on the patched contract
charges 10 MYR. Short stakes still pay the maximum fee, and `stakeBegin` is still reset by every
`stake`.

**Provenance.** Zokyo's recommendation ("Update stakeBegin after rewards are calculated") in the
[Magic Yearn report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-08-17-Magic%20Yearn.md).
The re-audit marks the issue Verified, but the report names no fix commit and Magic Yearn's
`MyStaking` source is not public, so the shipped change could not be checked. The patch does
what the recommendation says with the smallest edit: the two lines trade places in the PoC's
`MyStaking`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57531-stake-begin-time-updated-before-reward-calculation-in-mystak.sol](patch/src/test/57531-stake-begin-time-updated-before-reward-calculation-in-mystak.sol);
[test/57531-stake-begin-time-updated-before-reward-calculation-in-mystak_patch.sol](test/57531-stake-begin-time-updated-before-reward-calculation-in-mystak_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reset_timer_charges_max_fee` (control, original code) | PASS: fee 100 MYR, staker gets 900 MYR, 90 MYR over the long-stake fee |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `max fee`; sink holds 0 MYR; the same stake then charges 10 MYR and pays 990 MYR |
| `test_patched_feeFollowsStakeAgeAndTimerResets` (functionality) | PASS: year-old stake pays 10 MYR, 30-day-old stake pays 100 MYR, `stakeBegin` reset after each stake |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the divisor read that now comes
before the timer reset.

## PoC

```bash
cd 57531-stake-begin-time-updated-before-reward-calculation-in-mystak_exp
forge test -vv
```

## Sources

- AuditVault finding 57531
- Zokyo, Magic Yearn, 2022-08-17: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-08-17-Magic%20Yearn.md

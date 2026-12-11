# Magic Yearn MyStaking: stake stores claimable rewards twice

> **Vulnerability classes:** vuln/logic/reward-calculation
>
> **Reproduction:** faithful local reproduction of AuditVault 57532. `claimableAmount` already adds `unclaimedAmount`, and `stake` adds that total back onto `unclaimedAmount`.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57532-incorrect-storage-of-user-rewards-during-staking-in-mystakin.md -->
<!-- date: 2022-08 -->

## Root cause

`claimableAmount` returns fresh accrual plus `unclaimedAmount`. `stake` then does `unclaimedAmount += claimable`. The stored rewards are counted twice.

```solidity
uint256 claimable = claimableAmount(msg.sender);
// @> VULN: claimable already includes unclaimedAmount, so this doubles it
u.unclaimedAmount += claimable;
```

Two equal stakers share a 2,000 RWD pool, 1,000 each. The attacker's second `stake(0)` turns a stored 1,000 into 2,000. Their claim empties the pool.

## Attack path

```mermaid
flowchart TD
    A["Two stakers deposit equal stake"] --> B["2000 RWD is added, 1000 each"]
    B --> C["First stake stores the true 1000"]
    C --> D["Second stake adds claimable again"]
    D --> E["unclaimedAmount becomes 2000"]
    E --> F["Attacker claims the whole pool"]
    F --> G["Victim is paid 0 and the sink receives the stolen 1000"]
```

## Impact

The attacker is paid 2,000 RWD. The other staker is paid 0. 1,000 RWD of that payout is the victim's share and is forwarded to the sink. The fixed `stake` adds only the fresh accrual, and each staker claims 1,000 RWD.

## Fix

**Store the claimable total in stake() instead of adding it to unclaimedAmount.** `claimableAmount()`
already returns fresh accrual plus the stored `unclaimedAmount`, so `stake()` now assigns that total
to `unclaimedAmount` (`=` instead of `+=`). That is the only change: the storage layout, the
interface, `claimableAmount()` and `claim()` are as before.

```diff
     function stake(uint256 amount) external {
         UserInfo storage u = userInfo[msg.sender];
         uint256 claimable = claimableAmount(msg.sender);
-        // @> VULN: claimable already includes unclaimedAmount, so this doubles it
-        u.unclaimedAmount += claimable;
+        // FIX: claimable already includes unclaimedAmount, so store the total instead of adding it again
+        u.unclaimedAmount = claimable;
         if (amount > 0) {
             stakeToken.transferFrom(msg.sender, address(this), amount);
             u.amount += amount;
```

**Why it stops the exploit.** The attack's key step is the second `stake(0)`: with nothing new
accrued, `claimable` is just the 1,000 RWD already stored, and the vulnerable `+=` stores 2,000.
With the fix that call stores 1,000 again. The attacker's claim pays 1,000 RWD, the victim's claim
pays its 1,000, and the run's own check that the stored reward doubled (`require(storedTwice == 2000 ether, "doubled")`)
reverts with `doubled`, rolling the whole run back: the sink receives 0 RWD.

**Provenance.** Zokyo's [Magic Yearn report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-08-17-Magic%20Yearn.md)
recommends storing rewards correctly so staking cannot add extra rewards; the re-audit comment
marks it Resolved, but the report links no fix commit and no public Magic Yearn `MyStaking` source
was found. The patch implements the recommendation on the vulnerable line. The PoC's
`MyStakingFixed` control adds only the fresh accrual instead, which stores the same value.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57532-incorrect-storage-of-user-rewards-during-staking-in-mystakin.sol](patch/src/test/57532-incorrect-storage-of-user-rewards-during-staking-in-mystakin.sol);
[test/57532-incorrect-storage-of-user-rewards-during-staking-in-mystakin_patch.sol](test/57532-incorrect-storage-of-user-rewards-during-staking-in-mystakin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_stake_doubles_rewards` (control, original code) | PASS: attacker paid 2,000 RWD, victim 0, 1,000 RWD to the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `doubled`; sink holds 0 RWD, no payouts booked |
| `test_patched_repeatedStakeKeepsFairShare` (functionality) | PASS: two `stake(0)` calls keep 1,000 RWD stored; each staker is paid 1,000 RWD |
| `test_patched_topUpKeepsEarnedRewards` (functionality) | PASS: a 100 STK top-up keeps the earned 1,000 RWD; the next 2,000 RWD is split 2:1 on the new stake |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `stake()`. "Go to the fix" stops on the second `stake(0)`, where the
stored reward stays at 1,000 RWD.

## PoC

```bash
cd 57532-incorrect-storage-of-user-rewards-during-staking-in-mystakin_exp
forge test -vv
```

## Sources

- AuditVault finding 57532
- Zokyo, Magic Yearn, 2022-08-17: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2022-08-17-Magic%20Yearn.md

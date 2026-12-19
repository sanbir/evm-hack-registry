# NuCypher — deposit and withdrawAll sniff the same staked reward

> **Vulnerability classes:** vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/28529-reward-sniffing-mixbytes-none-nucypher-markdown.md -->
<!-- date: 2021-04 -->

## Key info

| | |
|---|---|
| **Protocol** | NuCypher |
| **Finding** | MixBytes, AuditVault 28529 |
| **Vulnerable code** | `PoolingStakingContractV2.withdrawAll` while deposits are enabled |
| **Harm** | 100 passes take 800 tokens from user1. User1 is owed 108199 against a free balance of 99200. Unstaked, the loop takes 0. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`withdrawAll` does not require deposits to be disabled. Reward includes `escrow.getAllTokens`, here 9000, even though those tokens are not free. A 100-token deposit is paid its slice of that 9000, 8 tokens, out of other users' free balance, and `totalWithdrawnReward` is not increased by the payment. The audited loop does this 100 times. The sniffer nets 800. User1 deposited 100000 and is then owed 108199, which is more than the 99200 left in the pool, so `withdrawAll` cannot pay them.

## The vulnerable code

Pre-fix `withdrawAll` from `7d47d3bc` (the parent of `7dfe82fb`, which added the deposit and withdraw rules). Worker fraction is 1 and `BASIS_FRACTION` is 10000, matching the report's `workerFraction = 1`.

```solidity
uint256 availableReward = getAvailableDelegatorReward(msg.sender);
uint256 value = availableReward.add(delegator.depositedTokens);
// totalWithdrawnReward is reduced, not increased by availableReward
// @> VULN: the reward inside `value` is paid and is not added to totalWithdrawnReward.
token.safeTransfer(msg.sender, value);
```

`getAvailableDelegatorReward()` with no argument is `staked + free - totalDeposited`, capped by the free balance. The 9000 staked tokens stay in that sum after every pass.

## Root cause

Staked tokens are treated as withdrawable reward, and the reward actually transferred is not recorded in `totalWithdrawnReward`. The next depositor sees almost the same 9000 and is paid again from the free deposits. Deposits stay enabled, so the deposit and the withdraw happen in one transaction.

## Preconditions

`escrow.getAllTokens(pool)` is 9000. User1 has deposited 100000. Deposits are enabled. The sniffer has 10000 tokens to recycle through 100 deposits of 100. No time change.

## Attack walkthrough

1. User1 deposits 100000. The escrow still reports 9000.
2. The sniffer deposits 100. Total deposited is 100100.
3. `withdrawAll` runs. Reward for that 100 is `9000 * 100 * 9999 / (100100 * 10000) = 8`.
4. The 100 deposit and the 8 reward are transferred. `totalWithdrawnReward` does not grow by 8.
5. After 100 passes the sniffer's balance is 800 above the 10000 they started with.
6. The pool's free balance is 99200.
7. User1 is owed `8199 + 100000 = 108199`. That is greater than 99200, so their `withdrawAll` cannot be paid.

Control sets `getAllTokens` to 0 before the same loop, which is the state the later `isWithdrawAllAllowed` check requires. Each pass pays 0 reward. The sniffer nets 0. The pool still holds user1's 100000.

## Diagrams

```mermaid
flowchart TD
    A["Escrow reports 9000 staked and user1 deposited 100000"] --> B["Sniffer deposits 100 and calls withdrawAll"]
    B --> C["VULN: 8 of reward is paid and not recorded"]
    C --> D["The same 9000 is still counted as reward"]
    D --> E["100 passes take 800"]
    E --> F["User1 is owed 108199 and the pool holds 99200"]
```

## Impact

The sniffer extracts 800 tokens from user1's deposit. The pool free balance falls from 100000 to 99200. User1 is owed 108199 and cannot withdraw. When the stake is zero, the same 100 passes extract 0 and the 100000 stays.

## Remediation

Do not pay `withdrawAll` while deposits are enabled, which is the check the report suggests. Also stop counting escrow stake as free reward, and add the paid reward to `totalWithdrawnReward` before the next depositor is measured.

## Fix

**Refuse withdrawAll while the escrow still holds this pool's stake.** `withdrawAll` now requires `escrow.getAllTokens(pool) == 0` before it pays the deposit and the reward. That is the `isWithdrawAllAllowed` check NuCypher shipped in [7dfe82fb](https://github.com/nucypher/nucypher/commit/7dfe82fb6efbead00854198206f05545193d4009), inlined here so the storage layout and the external interface stay as they are. Deposits, the reward formula, and the `totalWithdrawnReward` update are unchanged.

```diff
     function withdrawAll() public {
+        require(escrow.getAllTokens(address(this)) == 0, "Withdraw deposit and reward must be enabled");
         uint256 balance = token.balanceOf(address(this));

         Delegator storage delegator = delegators[msg.sender];
         ...
-        // @> VULN: the reward inside `value` is paid and is not added to totalWithdrawnReward.
+        // Paid only after the escrow stake is zero, so staked tokens are not free reward.
         token.safeTransfer(msg.sender, value);
```

**Why it stops the exploit.** The sniff deposits 100 and calls `withdrawAll` while `escrow.getAllTokens` is still 9000. That call now reverts with `Withdraw deposit and reward must be enabled`, before the 100 and the 8 of reward are transferred. `run()` rolls back, so user1 still holds 100000, the sniffer still holds 10000, and the pool holds 0. With the stake cleared and 10000 of real surplus in the pool, the same `withdrawAll` returns the 100000 deposit plus 9999 of reward to the delegator and 1 to the worker.

**Provenance.** MixBytes recommended requiring deposits to be disabled inside `withdrawAll`. Commit 7dfe82fb replaced the owner deposit flag with `isWithdrawAllAllowed()` (`escrow.getAllTokens(pool) == 0`) and the revert string used above, and it also gates `depositTokens` with `isDepositAllowed()`. This patch takes the `withdrawAll` predicate only. The synthetic `depositIsEnabled` flag stays true and is never toggled, so a `!depositIsEnabled` check would reject every withdrawal, including an honest one after the stake is gone. The shipped `withdrawAll` still does not add the paid reward to `totalWithdrawnReward`, and neither does this patch.

**Verified with Foundry.** The patched copy is [patch/src/test/28529-reward-sniffing-mixbytes-none-nucypher-markdown.sol](patch/src/test/28529-reward-sniffing-mixbytes-none-nucypher-markdown.sol). [test/28529-reward-sniffing-mixbytes-none-nucypher-markdown_patch.sol](test/28529-reward-sniffing-mixbytes-none-nucypher-markdown_patch.sol) runs the same `Exploit` against it.

```bash
cd 28529-reward-sniffing-mixbytes-none-nucypher-markdown_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_hundred_deposit_withdraws_sniff_800` (control, original code) | PASS: sniffed 800, pool free 99200, user1 owed 108199 |
| `test_control_unstaked_pool_pays_zero_reward` (control, stake 0) | PASS: sniffed 0, pool free 100000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Withdraw deposit and reward must be enabled`; user1 100000, sniffer 10000, pool 0 |
| `test_patched_unstakedWithdrawPaysDepositAndReward` (honest withdraw) | PASS: while 9000 is staked the 100000 stays; after the stake is cleared, 109999 returned and worker receives 1 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `withdrawAll`. "Go to the fix" stops on the new `require`, which reverts because the escrow still reports 9000.

## How to reproduce

```bash
cd 28529-reward-sniffing-mixbytes-none-nucypher-markdown_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/28529-reward-sniffing-mixbytes-none-nucypher-markdown.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/NuCypher/README.md
- Vulnerable file: `PoolingStakingContractV2.sol` at `7d47d3bc769ceb5a7de84c9e39f58a18d7c9de1f`
- Lifecycle fix: `7dfe82fb6efbead00854198206f05545193d4009`

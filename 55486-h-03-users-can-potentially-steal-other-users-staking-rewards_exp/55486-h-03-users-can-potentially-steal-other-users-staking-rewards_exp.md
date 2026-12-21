# Coinflip staking — a later deposit takes 80 of an earlier staker's yield

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55486-h-03-users-can-potentially-steal-other-users-staking-rewards.md -->
<!-- date: 2025-02 -->

## Key info

| | |
|---|---|
| **Protocol** | Coinflip staking |
| **Finding** | Pashov Audit Group, AuditVault 55486 |
| **Vulnerable code** | `Staking.stake` credits the raw deposit |
| **Harm** | Bob deposits 400 after the pool has doubled and withdraws 480. Alice's 200 of value falls to 120. A share-adjusted credit pays Bob 400 and leaves Alice 200. |
| **Chain** | local synthetic |

## TL;DR

`stake` adds the deposited amount to `stakedBalances`. `unstake` then pays `userStaked * balance / totalStaked`. Alice stakes 100. Yield of 100 arrives, so her claim is 200. Bob stakes 400 and is credited 400, not the 200 shares that the 2:1 ratio would give. His share of the resulting 600 is 480. He withdraws 80 more than he deposited. Alice is left with 120. Crediting `amount * totalStaked / balance` gives Bob 200 shares, he withdraws 400, and Alice keeps 200.

## The vulnerable code

```solidity
info.totalStaked += credited;
// @> VULN: the stake balance is the raw deposit, not a share of existing rewards
stakedBalances[token_][msg.sender] += amount;
```

`unstake` uses the balance the report quotes:

```solidity
uint256 userShare = (userStaked * totalTokenBalance) / info.totalStaked;
```

## Root cause

The stake balance is the token amount, while the exit price is the pool's token balance. A deposit that arrives after the balance has grown buys yield that was already there.

## Preconditions

Alice has staked 100 and the contract then holds 200, the report's doubled balance. Cooldown is 0, which the report allows when the wait is low, so Bob can exit in the same transaction. Yield is a plain transfer into the staking contract, the same place lost bets land. Bob is not an admin.

## Attack walkthrough

1. Alice stakes 100. `totalStaked` is 100.
2. 100 of yield is transferred in. Balance is 200.
3. Bob stakes 400. His stake balance becomes 400 and `totalStaked` becomes 500. Balance is 600.
4. His share is `400 * 600 / 500 = 480`.
5. He unstakes 480. The pool still holds 120 against Alice's 100 of stake.
6. On the share-adjusted pool his credit is `400 * 100 / 200 = 200`. He unstakes 400 and the pool still holds 200.

## Diagrams

```mermaid
flowchart TD
    A["Alice stakes 100 and 100 of yield arrives"] --> B["Bob stakes 400"]
    B --> C["VULN: his stake balance increases by 400"]
    C --> D["His share of 600 is 480"]
    D --> E["Alice is left with 120"]
    E --> F["A 200 share credit pays Bob 400 and leaves Alice 200"]
```

## Impact

Bob's balance rises by 80. That 80 is yield that the pre-deposit ratio assigned to Alice. She can later withdraw only 120 instead of 200. The share credit on the way in removes the 80.

## Remediation

When `totalStaked` and the token balance are nonzero, credit `amount * totalStaked / balance` instead of `amount`.

## Fix

**Credit stake deposits as shares of the pre-deposit pool.** `stake` now reads the token balance before the transfer and, when `totalStaked` and that balance are both nonzero, sets `credited = amount * totalStaked / bal`. It then adds `credited` to `totalStaked` and to `stakedBalances`. Storage layout and the `stake` / `unstake` signatures stay the same. The constructor flag `shareAdjusted` remains; both of its branches now credit shares. This is the share-mint formula Coinflip shipped in `finalizeStake`, quoted in the follow-up review ([Coinflip security review, 2025-02-19](https://github.com/pashov/audits/blob/master/team/md/Coinflip-security-review_2025-02-19.md)): if `currentShares == 0 || totalBalance == 0` mint 1:1, else `mintedShares = (depositAmount * currentShares) / totalBalance`.

```diff
         uint256 credited = amount;
-        if (shareAdjusted && info.totalStaked != 0) {
-            uint256 bal = StakeToken(token_).balanceOf(address(this));
+        uint256 bal = StakeToken(token_).balanceOf(address(this));
+        // FIX: mint shares of the pre-deposit pool, matching the shipped finalizeStake formula
+        if (info.totalStaked != 0 && bal != 0) {
             credited = amount * info.totalStaked / bal;
         }
         info.totalStaked += credited;
-        if (!shareAdjusted) {
-            // @> VULN: the stake balance is the raw deposit, not a share of existing rewards
-            stakedBalances[token_][msg.sender] += amount;
-        } else {
-            stakedBalances[token_][msg.sender] += credited;
-        }
+        // FIX: credit shares, not the raw deposit
+        stakedBalances[token_][msg.sender] += credited;
```

**Why it stops the exploit.** Alice stakes 100 and 100 of yield arrives, so the pool holds 200 against 100 of stake. Bob deposits 400. The patched `stake` credits `400 * 100 / 200 = 200` shares. `totalStaked` becomes 300 and the balance becomes 600, so Bob's claim is `200 * 600 / 300 = 400`. `run()` requires `bobShare == 480 ether` and reverts with `bob share`. The revert rolls the transfers back: Bob still holds 800, Alice still holds 400, and the pool is empty. The recorded profit is 0.

**Provenance.** Pashov H-03 ([Coinflip security review, 2025-02-05](https://github.com/pashov/audits/blob/master/team/md/Coinflip-security-review_2025-02-05.md)) recommended crediting the later deposit as a share of the current pool. The follow-up review of the same repository quotes the shipped `finalizeStake` formula above. `play-turbo/coinflip-contracts` is not publicly reachable, so the patch applies that quoted formula to this reduction's `stake`. The first-round recommendation did not spell out the zero-share / zero-balance 1:1 branch; the shipped code does, and the patch uses that branch.

**Verified with Foundry.** The patched copy is [patch/src/test/55486-h-03-users-can-potentially-steal-other-users-staking-rewards.sol](patch/src/test/55486-h-03-users-can-potentially-steal-other-users-staking-rewards.sol). [test/55486-h-03-users-can-potentially-steal-other-users-staking-rewards_patch.sol](test/55486-h-03-users-can-potentially-steal-other-users-staking-rewards_patch.sol) runs the same `Exploit` against it. The original [test/55486-h-03-users-can-potentially-steal-other-users-staking-rewards_exp.sol](test/55486-h-03-users-can-potentially-steal-other-users-staking-rewards_exp.sol) is the control.

```bash
cd 55486-h-03-users-can-potentially-steal-other-users-staking-rewards_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_harm_and_control` (control, original code) | PASS: `run()` completes; Bob's share is 480 and Alice is left with 120 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `bob share`; Bob still holds 800, Alice still holds 400, the pool is empty |
| `test_patched_stakeAndUnstakeStillWork` (functionality) | PASS: Alice stakes 100, yield of 100 arrives, she withdraws 200; a later 400 deposit is credited 200 shares, Bob withdraws 400, Alice's 200 remains |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the share mint, where Bob's 400 deposit is credited 200 shares.

## How to reproduce

```bash
cd 55486-h-03-users-can-potentially-steal-other-users-staking-rewards_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55486-h-03-users-can-potentially-steal-other-users-staking-rewards.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Coinflip-security-review_2025-02-05.md
- Reviewed tree: https://github.com/play-turbo/coinflip-contracts/tree/e8bc317e5cb0a7b27c91d23fc47c83b4524bfa8e

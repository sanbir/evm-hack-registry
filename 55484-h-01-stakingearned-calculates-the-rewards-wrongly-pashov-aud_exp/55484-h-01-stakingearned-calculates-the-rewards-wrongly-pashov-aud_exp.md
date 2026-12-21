# Coinflip staking pays a reward out of a pool that is already in deficit

> **Vulnerability classes:** vuln/arithmetic/reward-calculation · vuln/defi/reward-distribution

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55484-h-01-stakingearned-calculates-the-rewards-wrongly-pashov-aud.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Alice is paid 8 FLIP. She staked 10 of 100 and the contract holds 80, so the pool is in deficit |
| **Vulnerable contract** | `Staking.earned` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `earned` returns the user's share of the remaining balance while `balance < totalStaked` |

```mermaid
flowchart TD
    A["Alice staked 10 of totalStaked 100 and the contract holds 80"] --> B["earned computes 10 * 80 / 100"]
    B --> C["VULN the deficit branch returns 8"]
    C --> D["giveReward pays Alice 8 and the pool is left with 72"]
    B --> E["Control returns 0 while the balance is below totalStaked"]
    E --> F["Alice receives 0 and the 80 stays in the pool"]
```

## TL;DR

`earned` does `staked * 1e18 / totalStaked * balance / 1e18`. When the token balance is below `totalStaked`, the quoted function returns that share. The recommendation returns 0 until the pool is whole again.

Alice's stake is 10, `totalStaked` is 100, and the contract holds 80. Her share of the remaining balance is 8. `giveReward` transfers those 8 FLIP. The fixed `earned` returns 0, Alice receives nothing, and the pool stays at 80.

## The vulnerable code

```solidity
uint256 userShare = stakedBalances[user] * 1e18 / totalStaked * totalTokenBalance / 1e18;
if (totalTokenBalance < totalStaked) {
    return userShare; // @> VULN: a loss still pays the user their share of the remaining balance
}
```

## Impact

A distribution during a deficit pays depositors out of principal that is already short. Here that payment is 8 FLIP, and the pool falls from 80 to 72 against 100 staked.

## Fix

**Return 0 from earned while the pool is in deficit.** When `token.balanceOf(address(this))` is below `totalStaked`, `earned` returns 0 instead of the user's share of the remaining balance. `giveReward` then pays nothing. Storage layout and the external interface are unchanged.

```diff
         if (totalTokenBalance < totalStaked) {
             inDeficit = true;
-            return userShare; // @> VULN: a loss still pays the user their share of the remaining balance
+            return 0; // FIX: a deficit pays no reward
         }
```

**Why it stops the exploit.** Alice staked 10 of 100 and the contract holds 80. The quoted `earned` returned 8, and `giveReward` paid those 8 FLIP, leaving the pool at 72. With the fix, `earned` returns 0. The run's check `require(reward == 8 ether, "deficit still earns 8")` reverts, `giveReward` never runs, Alice holds 0, and the pool keeps 80. A later surplus still pays: with 120 in the pool, Alice's reward is 2 and the pool is left with 118.

**Provenance.** Pashov H-01 recommends returning 0 if `totalTokenBalance < info.totalStaked` ([Coinflip security review, 2025-02-05](https://github.com/pashov/audits/blob/master/team/md/Coinflip-security-review_2025-02-05.md)). The PDF marks H-01 Resolved against fixes-review commit `a3b2f1e75eed8c76aa3c4e03211540eb9b2aca99`, but `play-turbo/coinflip-contracts` is not publicly accessible, so the shipped source cannot be inspected. The patch applies the report's one-line recommendation to this PoC's `earned`. `StakingFixed` is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/55484-h-01-stakingearned-calculates-the-rewards-wrongly-pashov-aud.sol](patch/src/test/55484-h-01-stakingearned-calculates-the-rewards-wrongly-pashov-aud.sol); [test/55484-h-01-stakingearned-calculates-the-rewards-wrongly-pashov-aud_patch.sol](test/55484-h-01-stakingearned-calculates-the-rewards-wrongly-pashov-aud_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_deficit_pays_8` (control, original code) | PASS: Alice holds 8, the pool holds 72 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `deficit still earns 8`; Alice holds 0, the pool keeps 80 |
| `test_patched_surplusStillPaysReward` (functionality) | PASS: surplus of 120 pays Alice 2 and leaves 118; a pool at par pays 0 and keeps 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed `earned`. "Go to the fix" stops on the deficit branch that now returns 0.

## How to reproduce

```bash
cd 55484-h-01-stakingearned-calculates-the-rewards-wrongly-pashov-aud_exp
forge test -vv
```

`test_exploit_deficit_pays_8` asserts Alice holds 8 and the pool holds 72. `test_control_deficit_pays_0` asserts the fixed path pays 0 and leaves 80.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55484-h-01-stakingearned-calculates-the-rewards-wrongly-pashov-aud.md
- Pashov report: Coinflip security review, 2025-02-05

# Aegis Vault: one delegated wei makes exit revert and freezes 1000 ICHI

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41319-c-01-dos-attack-on-aegis-vault-when-staking-is-enabled-pasho.md -->
<!-- date: 2024-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 ICHI of the vault's own stake cannot leave the reward vault |
| **Vulnerable contract** | `RewardVault._checkSelfStakedBalance` |
| **Attacker EOA** | `0xda8e18557648ed0cf97272f620278913c4ff8f49` (the delegator) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-09 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | exit withdraws the full balance after delegation has reduced self-stake |

## TL;DR

`exit` loads the caller's full staked balance and passes that amount to `_checkSelfStakedBalance`. Self-stake is `balance - delegateTotalStaked`. Anyone can call `delegateStake` with the vault as the account. One wei makes self-stake smaller than the amount `exit` requests, so the call reverts and the vault's 1000 ICHI stays in the reward vault. The control withdraws only the self-staked portion and returns the 1000 ICHI to the vault.

## Background

Pashov Audit Group's September 2024 Aegis Vault review, finding C-01. With staking enabled, the vault's `preAction` and `setStakingStatus` call `rewardsVault.exit`. The Berachain reward vault's `exit` assumes the whole balance was self-staked. `delegateStake` lets a third party add to `delegateTotalStaked` for any account.

## The vulnerable code

```solidity
function _checkSelfStakedBalance(address account, uint256 amount) internal view {
    unchecked {
        uint256 balance = _accountInfo[account].balance;
        uint256 delegateTotalStaked = _delegateStake[account].delegateTotalStaked;
        uint256 selfStaked = balance - delegateTotalStaked;
        // @> VULN: exit asks for the full balance, so any delegated stake makes selfStaked < amount and the vault's tokens stay locked
        if (selfStaked < amount) revert InsufficientSelfStake();
    }
}
```

`exit` sets `amount` to `_accountInfo[msg.sender].balance` before this check.

## Root cause

The withdrawn amount and the self-staked amount are different once any delegate has staked to the account. The check treats that gap as a hard revert instead of withdrawing the self-staked part.

## Preconditions

- The vault has staked its own tokens, here 1000 ICHI.
- Staking is enabled, so the vault will call `exit` on the way into a deposit, withdrawal, or `setStakingStatus`.
- `delegateStake` is permissionless.

## Attack walkthrough

1. The vault stakes 1000 ICHI. Its reward-vault balance is 1000 ICHI and `delegateTotalStaked` is 0.
2. The attacker calls `delegateStake(vault, 1)`. The vault's balance becomes 1000 ICHI plus 1 wei, and the delegated total is 1 wei.
3. The vault calls `exit`. `amount` is the full balance.
4. `selfStaked` is 1 wei short. The check reverts.
5. The reward vault still holds 1000 ICHI plus 1 wei. The vault's token balance is 0.
6. The control exits with `balance - delegateTotalStaked` and the vault receives its 1000 ICHI back.

## Diagrams

```mermaid
flowchart TD
    A["Vault stakes 1000 ICHI"] --> B["Attacker delegate-stakes 1 wei to the vault"]
    B --> C["delegateTotalStaked is 1 wei"]
    C --> D["Vault calls exit for its full balance"]
    D --> E["VULN self-stake is less than amount and exit reverts"]
    E --> F["1000 ICHI stays in the reward vault"]
    C --> G["Control withdraws only the self-staked part"]
    G --> H["Control returns 1000 ICHI to the vault"]
```

## Impact

Every vault operation that must `exit` before it can proceed reverts. The 1000 ICHI the vault staked itself cannot be withdrawn, and disabling staking hits the same `exit`. One wei of delegated stake is enough.

## Remediation

Withdraw `balanceOf - getTotalDelegateStaked` and then claim rewards, instead of calling `exit` for the full balance.

## Fix

**Withdraw only the self-staked balance in exit.** `exit` now sets the withdrawn amount to `balance - delegateTotalStaked` and still runs `_checkSelfStakedBalance`. Storage layout and the external interface are unchanged. `RewardVaultFixed` is left as it was.

```diff
             uint256 selfStaked = balance - delegateTotalStaked;
-            // @> VULN: exit asks for the full balance, so any delegated stake makes selfStaked < amount and the vault's tokens stay locked
+            // Reject a request larger than the account's own stake (balance minus delegated stake).
             if (selfStaked < amount) revert InsufficientSelfStake();
         }
     }

     function exit() external virtual {
-        uint256 amount = _accountInfo[msg.sender].balance;
+        uint256 amount = _accountInfo[msg.sender].balance - _delegateStake[msg.sender].delegateTotalStaked;
         _checkSelfStakedBalance(msg.sender, amount);
         _withdraw(msg.sender, amount);
     }
```

**Why it stops the exploit.** After `delegateStake` of 1 wei, the vault's balance is 1000 ICHI plus 1 wei and its own stake is 1000 ICHI. `exit` now requests 1000 ICHI, the check passes, and `_withdraw` returns that 1000 ICHI. One wei stays escrowed. `Exploit.run` then hits `require(!ok, "exit succeeded")` and reverts, so the run rolls back: the vault still holds its 1000 ICHI and the reward vault's token balance is 0.

**Provenance.** Pashov C-01 recommends withdrawing `balanceOf - getTotalDelegateStaked` and then claiming rewards, instead of calling `exit` for the full balance ([report](https://github.com/pashov/audits/blob/master/team/md/Aegis-security-review-September.md)). This model has no separate `withdraw` and no reward token; `exit` is the only unstake path, and `RewardVaultFixed` already withdraws that difference. The patch applies the same subtraction inside `exit`. The self-stake check stays and now passes. Berachain's first public `RewardVault.exit` ([b984642164](https://github.com/berachain/contracts/blob/b984642164283fa002cab5d51268588da7316a45/src/pol/rewards/RewardVault.sol#L331-L335)) does that subtraction and then `getReward`; there is nothing to claim here. The Aegis fixes-review tree `0583052755dd9533f0b2dc1e2a6c16ca4ad3b8a1` is not publicly readable, so the caller-side change could not be copied. `delegateStake` stays permissionless.

**Verified with Foundry.** The patched copy is [patch/src/test/41319-c-01-dos-attack-on-aegis-vault-when-staking-is-enabled-pasho.sol](patch/src/test/41319-c-01-dos-attack-on-aegis-vault-when-staking-is-enabled-pasho.sol). [test/41319-c-01-dos-attack-on-aegis-vault-when-staking-is-enabled-pasho_patch.sol](test/41319-c-01-dos-attack-on-aegis-vault-when-staking-is-enabled-pasho_patch.sol) runs the same `Exploit` against it.

```bash
cd 41319-c-01-dos-attack-on-aegis-vault-when-staking-is-enabled-pasho_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_delegated_wei_freezes_vault_exit` (control, original code) | PASS: `exit` reverts, reward vault holds 1000 ICHI plus 1 wei, vault token balance 0 |
| `test_control_exit_withdraws_only_self_stake` (control, `RewardVaultFixed`) | PASS: exit returns 1000 ICHI, 1 wei stays escrowed |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `exit succeeded`; vault still holds 1000 ICHI, reward vault balance 0 |
| `test_patched_exitReturnsOnlySelfStake` (functionality) | PASS: with 1 wei delegated, exit returns 1000 ICHI and leaves the wei staked |
| `test_patched_fullExitWhenNothingDelegated` (functionality) | PASS: with nothing delegated, exit returns the full 1000 ICHI |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `exit`. "Go to the fix" stops on the subtraction that requests the self-staked 1000 ICHI.

## How to reproduce

```bash
cd 41319-c-01-dos-attack-on-aegis-vault-when-staking-is-enabled-pasho_exp
forge test -vv
```

`test_exploit_delegated_wei_freezes_vault_exit` asserts `exit` fails and the reward vault still holds 1000 ICHI plus 1 wei. `test_control_exit_withdraws_only_self_stake` asserts the vault recovers 1000 ICHI. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41319-c-01-dos-attack-on-aegis-vault-when-staking-is-enabled-pasho.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Aegis-security-review-September.md

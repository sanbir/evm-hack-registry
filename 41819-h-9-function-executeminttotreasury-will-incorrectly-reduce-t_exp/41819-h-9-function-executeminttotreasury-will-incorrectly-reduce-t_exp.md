# ZeroLend: executeMintToTreasury burns shares the last withdrawer still holds

> **Vulnerability classes:** `vuln/logic/incorrect-state-transition` · `vuln/arithmetic/underflow`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41819-h-9-function-executeminttotreasury-will-incorrectly-reduce-t.md -->
<!-- date: 2024-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 100 underlying locked. Bob's withdraw reverts |
| **Vulnerable contract** | `PoolLogic.executeMintToTreasury` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (Bob, the last supplier) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | supplyShares reduced for treasury shares that were never minted to a user |

## TL;DR

`executeMintToTreasury` transfers the accrued premium to the treasury and then subtracts `accruedToTreasuryShares` from `totalSupply.supplyShares`. Those shares were never added to anyone's `supplyBal`. Alice and Bob each hold 100 shares against 200 `supplyShares` and 250 underlying. After the call, `supplyShares` is 150. Alice can still withdraw 100. Bob's withdraw subtracts 100 from the remaining 50 and underflows. His 100 underlying stays in the pool.

## Background

Sherlock's June 2024 ZeroLend One contest, issue 375 (H-9), reported by imsrybr0 and others. `totalSupply.supplyShares` is supposed to equal the sum of `balances.supplyShares`. Premium taken on a flash loan increases `underlyingBalance` and `accruedToTreasuryShares` without minting shares to the treasury. The treasury mint then burns shares as if they existed. The suggested fix subtracts `amountToMint` from `underlyingBalance` instead.

## The vulnerable code

```solidity
asset.transfer(treasury, amountToMint);
totalSupply.supplyShares -= accrued; // @> VULN: burns shares that were never minted to a user
// FIX: totalSupply.underlyingBalance -= amountToMint;
```

`withdraw` then does `totalSupply.supplyShares -= shares` for the user. Once `supplyShares` is below the remaining users' balances, that subtraction underflows and the whole withdraw reverts.

```diff
- totalSupply.supplyShares -= accruedToTreasuryShares;
+ totalSupply.underlyingBalance -= amountToMint;
```

## Root cause

Treasury accrual is an amount of underlying, not a share balance. Burning it from `supplyShares` breaks the invariant that `supplyShares` is the sum of user balances. The last users in the withdrawal order are the ones who hit the underflow. Earlier users still fit under the reduced total.

## Preconditions

- Alice and Bob each have 100 `supplyBal`. `supplyShares` is 200.
- Underlying is 250. The extra 50 is premium counted in `underlyingBalance` and mirrored only by `accruedToTreasuryShares`.
- Normalized income is 1 ray, so 50 accrued shares mint 50 underlying.

## Attack walkthrough

1. `executeMintToTreasury` sends 50 underlying to the treasury and sets `supplyShares` to 150. Neither user's balance changes.
2. Alice withdraws 100. `supplyShares` becomes 50. She receives 100. The pool holds 100.
3. Bob withdraws 100. `supplyShares -= 100` underflows from 50. The call reverts.
4. Bob's `supplyBal` is still 100 and the pool still holds 100. `supplyShares` is 50, so the debit cannot succeed.
5. The control subtracts `underlyingBalance` instead. `supplyShares` stays 200, and Bob withdraws his 100. The pool ends empty.

## Diagrams

```mermaid
flowchart TD
    A["Alice and Bob each hold 100 shares and supplyShares is 200"] --> B["executeMintToTreasury sends 50 underlying to the treasury"]
    B --> C["VULN supplyShares is reduced by 50 shares nobody holds"]
    C --> D["Alice withdraws 100 and supplyShares falls to 50"]
    D --> E["Bob withdraws 100 and the subtraction underflows"]
    E --> F["Bob's 100 underlying stays locked in the pool"]
```

## Impact

Bob cannot withdraw. 100 underlying that backs his 100 shares stays in the pool, and every later attempt hits the same underflow. Alice was paid. The treasury received the 50 premium, which is the amount the function meant to move. The damage is the share burn, not that transfer. The fixed path pays Bob and leaves the pool empty.

## Remediation

Do not subtract `accruedToTreasuryShares` from `supplyShares`. Those shares were never minted. Subtract `amountToMint` from `underlyingBalance`, which is the diff in issue 375.

## Fix

**Debit underlyingBalance for the treasury transfer instead of supplyShares.** `executeMintToTreasury` now subtracts `amountToMint` from `totalSupply.underlyingBalance` and leaves `supplyShares` alone. Storage layout and the external interface are unchanged. `useFix` is still stored and the constructor still takes it, but the flag no longer selects the share burn: both values debit the underlying that was transferred.

```diff
             uint256 normalizedIncome = RAY;
             uint256 amountToMint = accrued * normalizedIncome / RAY;
             asset.transfer(treasury, amountToMint);
-            if (useFix) {
-                totalSupply.underlyingBalance -= amountToMint;
-            } else {
-                totalSupply.supplyShares -= accrued; // @> VULN: burns shares that were never minted to a user
-                // FIX: totalSupply.underlyingBalance -= amountToMint;
-            }
+            // Those shares were never minted onto a user, so supplyShares is left alone.
+            totalSupply.underlyingBalance -= amountToMint; // FIX: debit the underlying that left
         }
```

**Why it stops the exploit.** The treasury mint still sends 50 underlying, and `underlyingBalance` falls from 250 to 200. `supplyShares` stays 200. Alice's withdraw leaves 100 shares, which still covers Bob's 100, so his withdraw pays him 100 and the pool's token balance goes to 0. The run then hits `require(bobReverted, "bob withdraw reverted")` and reverts, because Bob's withdraw succeeded. The revert rolls the call back: the pool still holds its 250, both suppliers still hold 100 shares, and the treasury holds 0. On that same seeded pool, calling the patched mint and both withdraws pays Alice 100 and Bob 100 and leaves the pool empty.

**Provenance.** This is the mitigation in [Sherlock issue 375](https://github.com/sherlock-audit/2024-06-new-scope-judging/issues/375): replace `totalSupply.supplyShares -= accruedToTreasuryShares` with `totalSupply.underlyingBalance -= amountToMint`. The sponsor marked the issue Will Fix on 2024-11-22. The contest snapshot of `PoolLogic.sol` still subtracts `supplyShares`, and no public fix commit was found. Duplicate reports that only delete the `supplyShares` line were not used: the lead issue also debits `underlyingBalance`, because the premium was counted there. The synthetic file already applied that debit on the `useFix == true` branch used by the control test. The patched copy applies it on every call.

**Verified with Foundry.** The patched copy is [patch/src/test/41819-h-9-function-executeminttotreasury-will-incorrectly-reduce-t.sol](patch/src/test/41819-h-9-function-executeminttotreasury-will-incorrectly-reduce-t.sol). [test/41819-h-9-function-executeminttotreasury-will-incorrectly-reduce-t_patch.sol](test/41819-h-9-function-executeminttotreasury-will-incorrectly-reduce-t_patch.sol) runs the same `Exploit` against it. The control is the PoC's own test.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_last_withdrawer_is_locked` (control, original code) | PASS: Bob's withdraw reverts, he still holds 100 shares, the pool holds 100, `supplyShares` is 50 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `bob withdraw reverted`; after the rollback the pool still holds 250 and both suppliers still hold 100; the same pool then pays Alice 100 and Bob 100 and ends with 0 |
| `test_patched_suppliersWithdrawAfterMint` (functionality) | PASS: with `useFix` false and with `useFix` true, the mint leaves 200 shares and debits underlying from 250 to 200; a second mint is a no-op; a partial withdraw of 40 leaves 60 shares; both suppliers exit and the pool is empty. With no accrual the mint leaves 200 underlying and both suppliers still exit |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed pool. "Go to the fix" stops on the line that subtracts the 50 from `underlyingBalance`.

## How to reproduce

```bash
cd 41819-h-9-function-executeminttotreasury-will-incorrectly-reduce-t_exp
forge test -vv
```

`test_exploit_last_withdrawer_is_locked` asserts Bob's withdraw reverts, his balance is still 100, and the pool holds 100. `test_control_fix_lets_bob_withdraw` asserts the underlying subtraction lets Bob exit and empties the pool. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41819-h-9-function-executeminttotreasury-will-incorrectly-reduce-t.md
- Sherlock issue 375: https://github.com/sherlock-audit/2024-06-new-scope-judging/issues/375
- Share accounting: https://github.com/sherlock-audit/2024-06-new-scope/blob/main/zerolend-one/contracts/core/pool/configuration/PositionBalanceConfiguration.sol#L94-L95
- Premium counted as underlying: https://github.com/sherlock-audit/2024-06-new-scope/blob/main/zerolend-one/contracts/core/pool/logic/FlashLoanLogic.sol#L118

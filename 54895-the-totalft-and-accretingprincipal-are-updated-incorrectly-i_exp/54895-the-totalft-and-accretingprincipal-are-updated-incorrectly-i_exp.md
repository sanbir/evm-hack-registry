# Term Structure: withdrawAssets subtracts the withdrawal twice and locks the rest

> **Vulnerability classes:** vuln/logic/state-update · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/54895-the-totalft-and-accretingprincipal-are-updated-incorrectly-i.md -->
<!-- date: 2025-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 150 FT stuck after a 200 FT deposit and a 50 FT withdrawal |
| **Vulnerable contract** | `Vault.withdrawAssets` |
| **Attacker EOA** | `0x5489500000000000000000000000000000000001` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `_totalFt` and `_accretingPrincipal` are decremented twice when cash covers the withdrawal |

## TL;DR

When the vault already holds the assets, `withdrawAssets` subtracts `amount` and then subtracts `amount` again at the bottom of the function. A 50 FT withdrawal cuts `totalFt` by 100 while only 50 tokens leave. The remaining shares then price a withdrawal that underflows on the second subtraction, so 150 FT cannot be withdrawn. The fixed function subtracts once and returns the full 200.

## Background

Cantina's February 2025 Term Structure competition, reported by Nyksx. The contest log showed a 1e8 withdrawal moving `totalFt` by 2e8. The team removed the trailing decrements in PRs 4 and 5.

## The vulnerable code

```solidity
if (assetBalance >= amount) {
    token.safeTransfer(recipient, amount);
    _totalFt -= amount;
    _accretingPrincipal -= amount;
}
// @> VULN: the withdrawal was already subtracted above, so totalFt falls by twice the tokens that left
_totalFt -= amount;
_accretingPrincipal -= amount;
```

## Root cause

The sufficient-balance branch updates the totals, and the lines that were meant for the other branch still run afterward.

## Preconditions

- The vault's token balance is at least the withdrawal. This run deposits 200 and withdraws 50.
- A later withdrawal uses the understated `totalFt` as the share price.

## Attack walkthrough

1. Deposit 200 FT. `totalFt` and the share supply are 200.
2. Withdraw 50 shares. The transfer sends 50. Both pairs of subtractions run, so `totalFt` is 100 and the cash left is 150.
3. Withdraw the remaining 150 shares. The payout is 100, and the second subtraction underflows.
4. The call reverts. 150 FT stays in the vault. The depositor holds 50.
5. The fixed vault subtracts once. Withdrawing 200 returns 200 and leaves `totalFt` at 0.

## Diagrams

```mermaid
flowchart TD
    A["Deposit 200 FT"] --> B["Withdraw 50 and transfer 50"]
    B --> C["VULN subtracts 50 again"]
    C --> D["totalFt is 100 while 150 FT remains"]
    D --> E["The rest of the shares underflow"]
    E --> F["150 FT stays locked in the vault"]
```

## Fix

**Subtract each withdrawal from totalFt once.** `withdrawAssets` transfers the assets, then subtracts `amount` from `_totalFt` and `_accretingPrincipal` a single time. The cash branch no longer subtracts before that, and neither does the short-cash branch. Storage layout and the function's interface are unchanged.

```diff
         if (assetBalance >= amount) {
             token.safeTransfer(recipient, amount);
-            _totalFt -= amount;
-            _accretingPrincipal -= amount;
         } else {
             amountLeft -= assetBalance;
             if (amountLeft > 0) {
                 uint256 maxWithdraw = amount - amountLeft;
                 revert InsufficientFunds(maxWithdraw, amount);
             }
-            _totalFt -= amount;
-            _accretingPrincipal -= amount;
         }
-        // @> VULN: the withdrawal was already subtracted above, so totalFt falls by twice the tokens that left
+        // Subtract this withdrawal once, after the assets move.
         _totalFt -= amount;
         _accretingPrincipal -= amount;
```

**Why it stops the exploit.** The same run deposits 200 FT and withdraws 50. `totalFt` goes from 200 to 150, so the run's check that it fell to 100 reverts with `ft`. That rolls the run back: the vault's FT balance is 0. Separately, withdrawing 50 and then the remaining 150 returns 200 FT and leaves `totalFt` at 0. Calling `withdrawAssets` for 201 FT while the vault holds 200 reverts `InsufficientFunds(200, 201)` and leaves `totalFt` at 200.

**Provenance.** This follows the published [`OrderManager.withdrawAssets`](https://github.com/term-structure/termmax-contract/blob/88a88597948ca1aca216986ec73de5e37a57de7b/contracts/v1/vault/OrderManager.sol#L180-L235): the subtraction inside `if (assetBalance >= amount)` is gone, and the totals are updated once after the branch. That function also scales `amount` by `DECIMAL_BASE_SQ`; this model accounts 1:1, so the scale is not applied. Cantina's sample deleted the trailing lines and kept the in-branch subtraction, and the finding says that was addressed in PR 4 and PR 5. Those PRs are not in the public contest snapshot, and the published function does not match that sample. The model's short-cash branch also subtracted before the trailing lines, which the contest `OrderManager` never did; those lines are removed so that path cannot subtract twice.

**Verified with Foundry.** Patched source: [patch/src/test/54895-the-totalft-and-accretingprincipal-are-updated-incorrectly-i.sol](patch/src/test/54895-the-totalft-and-accretingprincipal-are-updated-incorrectly-i.sol). Tests: [test/54895-the-totalft-and-accretingprincipal-are-updated-incorrectly-i_patch.sol](test/54895-the-totalft-and-accretingprincipal-are-updated-incorrectly-i_patch.sol). Run from this folder:

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_decrement_locks_the_rest` (control, original code) | PASS: 50 FT paid, `totalFt` is 100, the second withdrawal reverts, 150 FT stays in the vault |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `ft`; vault FT balance 0, `totalFt` 0 |
| `test_patched_partialWithdrawReturnsTheRest` (functionality) | PASS: after 50 FT, `totalFt` is 150000000000000000000; the rest returns 200000000000000000000; 201 FT against 200 cash reverts and `totalFt` stays 200 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed vault. "Go to the fix" stops on the single subtraction that takes `totalFt` from 200 to 150.

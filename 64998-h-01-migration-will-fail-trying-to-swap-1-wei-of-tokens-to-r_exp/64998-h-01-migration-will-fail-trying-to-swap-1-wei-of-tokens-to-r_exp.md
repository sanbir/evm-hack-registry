# g8keep migration reverts on a 1-wei swap and leaves 1,000,000 tokens in the old pool

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64998-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Protocol** | g8keep |
| **Finding** | Pashov H-01, AuditVault 64998 |
| **Vulnerable code** | `Migrator._adjustPoolPrice` |
| **Harm** | 1,000,000 old tokens stay in the old pool; the user receives 0 new tokens |
| **Chain** | local synthetic |

## TL;DR

When the pool sqrt price is below the target, migration swaps `int256(uint256(1))`. One wei moves the price from 100 to 101, not to 1000. `adjustFailed` stays true, `migrate()` reverts, and the 1,000,000 tokens never leave the old pool. Swapping the 900-point distance reaches 1000 and the user receives 1,000,000 new tokens.

## The vulnerable code

```solidity
} else {
    // @> VULN: 1 wei of the quote token cannot move sqrt price from 100 to the target 1000
    IUniswapV3Pool(poolAddress).swap(address(this), false, int256(uint256(1)), sqrtPriceX96, "");
}
(uint160 sqrtPriceX96New,,,,,,) = IUniswapV3Pool(poolAddress).slot0();
adjustFailed = sqrtPriceX96 != sqrtPriceX96New;
```

The control passes the distance to the target, `900`, and the pool writes the limit.

## Root cause

The else branch hardcodes a 1-wei specified amount. That amount cannot travel from sqrt price 100 to 1000, so the equality check against the target fails on every attempt and migration always reverts.

## Preconditions

The pool's starting sqrt price is below the target. The old pool holds 1,000,000 tokens. No privileged role is required to observe the failed migration.

## Attack walkthrough

1. 1,000,000 old tokens are deposited in the old pool.
2. `migrate()` calls `_adjustPoolPrice`.
3. The else branch swaps 1 wei toward target 1000.
4. The pool price becomes 101. `adjustFailed` is true.
5. `migrate()` reverts. The old pool still holds 1,000,000 and the user holds 0 new tokens.

## Diagrams

```mermaid
flowchart TD
    A["Old pool holds 1000000 tokens"] --> B["migrate calls adjustPoolPrice"]
    B --> C["VULN: swap specifies 1 wei"]
    C --> D["Sqrt price moves from 100 to 101"]
    D --> E["adjustFailed is true and migrate reverts"]
    E --> F["1000000 tokens stay in the old pool"]
```

## Impact

The migration cannot complete. 1,000,000 tokens remain in the old pool and the user receives none of the new token. The control swap reaches sqrt price 1000, burns the old balance, and mints 1,000,000 new tokens to the user.

## Remediation

Swap the amount required to reach the target price, and compare the resulting price with a tolerance instead of exact equality.

## Fix

**Swap the amount that reaches the target price, not 1 wei.** When the pool price is below the
target, `_adjustPoolPrice` now swaps the gap to the target, `sqrtPriceX96 - sqrtPriceX96Start`,
instead of a hardcoded `int256(uint256(1))`. Only that line (and its comment) changes; storage
layout and the external interface are unchanged.

```diff
         if (sqrtPriceX96Start > sqrtPriceX96) {
             IUniswapV3Pool(poolAddress).swap(address(this), true, int256(uint256(tokenAmount)), sqrtPriceX96, "");
         } else {
-            // @> VULN: 1 wei of the quote token cannot move sqrt price from 100 to the target 1000
-            IUniswapV3Pool(poolAddress).swap(address(this), false, int256(uint256(1)), sqrtPriceX96, "");
+            // FIX: swap the amount that moves the price from sqrtPriceX96Start to the target sqrtPriceX96
+            IUniswapV3Pool(poolAddress).swap(address(this), false, int256(uint256(sqrtPriceX96 - sqrtPriceX96Start)), sqrtPriceX96, "");
         }
         (uint160 sqrtPriceX96New,,,,,,) = IUniswapV3Pool(poolAddress).slot0();
         adjustFailed = sqrtPriceX96 != sqrtPriceX96New;
```

**Why it stops the exploit.** The failure needs the swap to stop short of the target: 1 wei moves
the sqrt price from 100 to 101, `adjustFailed` is true and `migrate()` reverts. With the fix the
swap amount is 1000 - 100 = 900, the pool runs to its price limit, `slot0` returns 1000 and
`adjustFailed` is false. `migrate()` burns the old pool's 1,000,000 old tokens and mints
1,000,000 new tokens to the user. The PoC's `run()` requires the migration to revert, so on the
patched code it reverts with `migration should revert`.

**Provenance.** Pashov Audit Group H-01
([report](https://github.com/pashov/audits/blob/master/team/md/g8keep-security-review_2024-12-12.md))
recommends calculating the exact amount needed to reach the target price, swapping it, and
allowing a tolerance on the final price check. The report lists a fixes-review commit
(`g8keep/audit-v2` 7759b78), but that repository is not public, so the shipped code could not be
read. In this reduction the pool moves one price unit per unit swapped, so the exact amount is the
price gap; on a real Uniswap V3 pool it is the token1 amount that moves the price to
`sqrtPriceX96`. The tolerance is not adopted: with the right amount the swap stops exactly at its
price limit, so the strict comparison passes, and the root cause is the amount alone.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64998-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r.sol](patch/src/test/64998-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r.sol);
[test/64998-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r_patch.sol](test/64998-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_migration_reverts_and_tokens_stay` (control, original code) | PASS: `migrate()` reverts; 1,000,000 old tokens stay in the old pool, the user has 0 new tokens |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `migration should revert`; the same migration then reaches sqrt price 1000, leaves 0 in the old pool and gives the user 1,000,000 new tokens |
| `test_patched_migrationConvertsOldPoolBalance` (functionality) | PASS: another user's 42,000 tokens convert 1:1 at the target price; a second migration of 7 more on the same pool also succeeds |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed migrator. "Go to the fix" stops on the swap that now carries the gap
to the target instead of 1 wei.

## How to reproduce

```bash
cd 64998-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/64998-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/g8keep-security-review_2024-12-12.md

# g8keep: migration swaps 1 wei and leaves 1000 tokens unmigrated

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/logic/price-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45306-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 tokens stay in the migrator. The pool receives 0 |
| **Vulnerable contract** | `Migrator._adjustPoolPrice` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Hardcoded 1 wei swap cannot reach the target sqrt price |

## TL;DR

`_adjustPoolPrice` adds temporary liquidity, then swaps. When the pool price is below the target it calls `swap` with `int256(uint256(1))`. One wei stops at the constrained tick, sqrt price 1001. The target is 5000, so `adjustFailed` stays true and `migrate` returns without moving the inventory. 1000 tokens remain in the migrator and the pool balance is 0. Swapping the 4000 units between the start price and the target reaches 5000 and moves all 1000 tokens.

## Background

Pashov Audit Group's g8keep review of 12 December 2024, finding H-01, against `g8keep/audit-v2` at `7ed875cf8104c6267be505ca8c31372448a6f16e`. The curve migrates its inventory into a Uniswap V3 pool only after the pool price equals the target. The report says a 1 wei ETH swap reaches `constrainedTickUpper` and not the target, so migration cannot complete.

## The vulnerable code

```solidity
if (sqrtPriceX96Start > sqrtPriceX96) {
    pool.swap(address(this), true, int256(uint256(tokenAmount)), sqrtPriceX96, "");
} else {
    // @> VULN: 1 wei stops at constrainedTickUpper and cannot reach sqrtPriceX96
    pool.swap(address(this), false, int256(uint256(1)), sqrtPriceX96, "");
}
(uint160 sqrtPriceX96New,,,,,,) = pool.slot0();
adjustFailed = sqrtPriceX96 != sqrtPriceX96New;
```

The recommended change uses the amount required to reach the target, and allows a small tolerance when comparing the resulting price with that target.

```diff
- pool.swap(address(this), false, int256(uint256(1)), sqrtPriceX96, "");
+ pool.swap(address(this), false, int256(sqrtPriceX96 - sqrtPriceX96Start), sqrtPriceX96, "");
```

## Root cause

The upward swap hardcodes 1 wei. In this reduction the pool moves one price unit per wei and caps an amount of 1 at the constrained tick, which is start plus 1. Start is 1000 and the target is 5000, so the post-swap `slot0` price is 1001. `adjustFailed` is true and the transfer into the pool is skipped.

The pool here is a mock of that price step. It is not a full Uniswap V3 deployment. The mocked step is the one the report describes: 1 wei reaches the constrained tick and not the target.

## Preconditions

- The curve already holds the migration inventory. This run uses 1000 tokens.
- The current sqrt price is 1000 and the target is 5000, so the code takes the `else` branch.
- Temporary liquidity is added before the swap, as in `_adjustPoolPrice`.

## Attack walkthrough

1. 1000 tokens are minted and transferred to the migrator.
2. `migrate` reads the start price 1000 and the target 5000.
3. Temporary liquidity is recorded, then `swap` is called with amount 1.
4. The pool price becomes 1001. `slot0` does not match 5000.
5. `adjustFailed` is stored and `migrate` returns. The pool balance stays 0.
6. The control swaps 4000 units, the price becomes 5000, and the pool holds the 1000 tokens.

## Diagrams

```mermaid
flowchart TD
    A["Migrator holds 1000 tokens"] --> B["Start price 1000 and target 5000"]
    B --> C["VULN swap uses 1 wei"]
    C --> D["Price stops at the constrained tick 1001"]
    D --> E["adjustFailed is true"]
    E --> F["1000 tokens stay in the migrator"]
    B --> G["Control swaps the 4000 unit gap"]
    G --> H["Price is 5000 and the pool receives 1000"]
```

## Impact

The migration inventory of 1000 tokens never leaves the migrator. The Uniswap pool that should have received them holds 0. Holders cannot complete the move to the secondary pool. The control, which swaps the distance to the target, empties the migrator and leaves 1000 tokens in the pool.

## Remediation

Pass the amount that reaches `sqrtPriceX96`, not `1`, and compare the resulting price with a small tolerance instead of strict equality. That is the change recommended on H-01.

## Fix

**Swap the amount that reaches the target price, not 1 wei.** When the pool price is below the
target, `_adjustPoolPrice` now swaps `sqrtPriceX96 - sqrtPriceX96Start` instead of
`int256(uint256(1))`. That is the only change: the storage layout, the interface, the downward
branch and the strict price check after the swap are as before.

```diff
         if (sqrtPriceX96Start > sqrtPriceX96) {
             pool.swap(address(this), true, int256(uint256(tokenAmount)), sqrtPriceX96, "");
         } else {
-            // @> VULN: 1 wei stops at constrainedTickUpper and cannot reach sqrtPriceX96
-            pool.swap(address(this), false, int256(uint256(1)), sqrtPriceX96, "");
+            // FIX: swap the amount that moves the price from sqrtPriceX96Start to sqrtPriceX96
+            pool.swap(address(this), false, int256(uint256(sqrtPriceX96 - sqrtPriceX96Start)), sqrtPriceX96, "");
         }
         (uint160 sqrtPriceX96New,,,,,,) = pool.slot0();
         adjustFailed_ = sqrtPriceX96 != sqrtPriceX96New;
```

**Why it stops the exploit.** The harm is the stuck inventory: the 1 wei swap stops at the
constrained tick 1001, `adjustFailed` is true and `migrate` returns with 1000 tokens still on the
migrator. With the fix the swap amount is 5000 - 1000 = 4000, the pool runs to its price limit and
the price is 5000. `adjustFailed` is false and `migrate` transfers all 1000 tokens into the pool.
The run's check that adjustment failed (`require(migrator.adjustFailed(), "price not reached")`)
reverts with `price not reached`. Replaying the same steps without that check leaves 0 tokens on
the migrator and 1000 in the pool at price 5000.

**Provenance.** Pashov Audit Group's recommendation on H-01
([report](https://github.com/pashov/audits/blob/master/team/md/g8keep-security-review_2024-12-12.md)):
calculate the exact amount required to reach the target price and swap it. The report lists a
fixes review commit (`g8keep/audit-v2` `7759b78`) and the finding is recorded as fixed, but that
repository is private, so the shipped code could not be checked. In this reduction the pool moves
one price unit per unit swapped, so the exact amount is the price gap; on a real Uniswap V3 pool
it is the token1 amount that moves the price to `sqrtPriceX96`. The recommendation's second part,
a tolerance on the final price comparison, is not adopted here: with the right amount the swap
stops exactly at its price limit, so the strict comparison already passes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45306-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r.sol](patch/src/test/45306-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r.sol);
[test/45306-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r_patch.sol](test/45306-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_one_wei_swap_leaves_1000_tokens_unmigrated` (control, original code) | PASS: price stops at 1001, `adjustFailed` true, 1000 tokens on the migrator, 0 in the pool |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `price not reached`; the same steps reach price 5000, the pool holds 1000 tokens, the migrator 0 |
| `test_patched_migratesFromAnyStartPrice` (functionality) | PASS: deposits of 250 tokens migrate from start prices 1000, 4999 and 6000 (the downward branch); each ends at 5000 with the pool holding 250 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed migrator. "Go to the fix" stops on the swap that now uses the gap to
the target as its amount.

## How to reproduce

```bash
cd 45306-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r_exp
forge test -vv
```

`test_exploit_one_wei_swap_leaves_1000_tokens_unmigrated` asserts `adjustFailed`, a price of 1001, and 1000 tokens still on the migrator. `test_control_exact_swap_migrates_1000_tokens` asserts a price of 5000 and 1000 tokens in the pool. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45306-h-01-migration-will-fail-trying-to-swap-1-wei-of-tokens-to-r.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/g8keep-security-review_2024-12-12.md
- Reviewed tree: https://github.com/g8keep/audit-v2/tree/7ed875cf8104c6267be505ca8c31372448a6f16e

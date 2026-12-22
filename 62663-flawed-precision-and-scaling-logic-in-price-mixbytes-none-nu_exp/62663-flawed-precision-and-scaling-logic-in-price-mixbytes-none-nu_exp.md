# Tapio `price()` — two inverted feeds borrow 10^18 times too much

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62663-flawed-precision-and-scaling-logic-in-price-mixbytes-none-nu.md -->
<!-- date: 2025-09 -->

## Key info

| | |
|---|---|
| **Protocol** | NUTS Finance Tapio |
| **Finding** | MixBytes, AuditVault 62663 |
| **Vulnerable code** | `ChainlinkCompositeOracleProvider.price` |
| **Harm** | 1 unit of collateral borrows `2.5e35` stable instead of `2.5e17` (factor `1e18`) |
| **Chain** | local synthetic |

## TL;DR

`price()` starts from a 36-decimal accumulator (`PRECISION = 1e36`). For every inverted feed it multiplies that accumulator by `(10**assetDecimals) * (10**feed.decimals()) / feedPrice` and never scales back down by `PRECISION` until the return. Two inverted 8-decimal feeds quoting $2 should mean `0.5 * 0.5 = 0.25` (price `2.5e17`). The second `10**18` leaves the returned price at `2.5e35`. Borrowing `1e18` collateral mints `2.5e35` stable. The fixed fold mints `2.5e17`.

## The vulnerable code

The multiplier is the operation the report describes. The marker sits on the line that applies it.

```solidity
uint256 multiplier =
    (10 ** uint256(assetDecimals)) * (10 ** uint256(cfg.feed.decimals())) / uint256(feedPrice);
// @> VULN: both exponents are reapplied, so each inverted feed inflates the scale by 10**assetDecimals
highPrecisionPrice = highPrecisionPrice * multiplier;
```

The recommended fold keeps one scale and converts once:

```solidity
uint256 rate = scaling * (10 ** feedDecimals) / feedPrice;
highPrecisionPrice = highPrecisionPrice * rate / scaling;
return highPrecisionPrice * 10 ** 18 / scaling;
```

## Root cause

`assetDecimals` is applied inside every inverted iteration, so the accumulator's exponent grows by 18 on each extra inverted feed. With feed price `2e8` and feed decimals `8`, the per-feed multiplier is `5e17`. Starting from `1e36`:

- after one feed: `5e53`, and `/ 1e36` would still be the fair `5e17`
- after two feeds: `2.5e71`, and `/ 1e36` is `2.5e35`

The fair composition is `2.5e17`. The ratio is `10**18`.

## Preconditions

Two inverted Chainlink feeds, each 8 decimals, each answering `2e8`. The borrower posts `1e18` units of collateral. No privileged role is required.

## Attack walkthrough

1. The fair fold of the same two feeds returns `2.5e17`.
2. `Lender.borrow` calls `price()`.
3. The inverted branch multiplies the `1e36` accumulator by `5e17` twice.
4. The returned price is `2.5e35`.
5. The lender mints `1e18 * 2.5e35 / 1e18 = 2.5e35` stable to the borrower.

The fixed lender, given the same feeds, mints `2.5e17`.

## Diagrams

```mermaid
flowchart TD
    A["Borrower posts 1 unit of collateral"] --> B["Lender calls price"]
    B --> C["Accumulator starts at 1e36"]
    C --> D["VULN: each inverted feed multiplies by 10 to the assetDecimals"]
    D --> E["Two 2-dollar feeds return 2.5e35 instead of 2.5e17"]
    E --> F["Borrower is minted 1e18 times too much stable"]
```

## Impact

A one-unit borrow draws `250000000000000000000000000000000000` stable instead of `250000000000000000`. That is unbacked issuance of `10**18` times the collateral's fair value. The control path pays the fair `2.5e17`.

## Remediation

Build one `rate` per feed on the shared `1e36` scale, divide the accumulator by that scale on every iteration, and convert to the oracle's output decimals a single time on the way out.

## Fix

**Keep every inverted feed on the 1e36 scale and convert to output decimals once.** Each
inverted feed now contributes `PRECISION * 10**feed.decimals() / feedPrice`, and the accumulator
is divided by `PRECISION` right after, so `10**assetDecimals` is no longer multiplied in once per
feed. `price()` converts the 1e36 accumulator to the output decimals a single time on return,
using a new `decimals()` view with the audited contract's rule (the last feed decides). The
non-inverted branch, the storage layout and the existing functions' signatures are unchanged.

```diff
             if (cfg.isInverted) {
                 uint256 multiplier =
-                    (10 ** uint256(assetDecimals)) * (10 ** uint256(cfg.feed.decimals())) / uint256(feedPrice);
-                // @> VULN: both exponents are reapplied, so each inverted feed inflates the scale by 10**assetDecimals
-                highPrecisionPrice = highPrecisionPrice * multiplier;
+                    PRECISION * (10 ** uint256(cfg.feed.decimals())) / uint256(feedPrice);
+                // FIX: the rate is on the 1e36 scale and is divided back out, so the accumulator stays at 1e36
+                highPrecisionPrice = highPrecisionPrice * multiplier / PRECISION;
             } else {
                 highPrecisionPrice = highPrecisionPrice * uint256(feedPrice) / (10 ** uint256(currentDecimals));
             }
         }
-        return highPrecisionPrice / PRECISION;
+        return highPrecisionPrice * (10 ** decimals()) / PRECISION; // FIX: convert to output decimals once
     }
+
+    /// Output decimals of price(): the last feed decides, as in the audited contract.
+    function decimals() public view returns (uint256) {
+        FeedCfg memory last = feeds[feeds.length - 1];
+        return last.isInverted ? uint256(assetDecimals) : uint256(last.feed.decimals());
+    }
```

**Why it stops the exploit.** The over-borrow comes from the accumulator taking another
`10**18` on the second inverted feed. With the fix the per-feed rate is `1e36 * 1e8 / 2e8 = 5e35`
and the accumulator goes `1e36 -> 5e35 -> 2.5e35`, staying on one scale. The single conversion
returns `2.5e35 * 1e18 / 1e36 = 2.5e17`, so `Lender.borrow(1e18)` mints the fair `2.5e17` stable
instead of `2.5e35`. The PoC's own `require(got == BUGGY_BORROW)` then reverts with
`buggy borrow` and the run is rolled back: no stable is issued.

**Provenance.** The fix is MixBytes' recommendation
([report, finding 4](https://github.com/mixbytes/audits_public/blob/master/NUTS%20Finance/Tapio/README.md#4-flawed-precision-and-scaling-logic-in-price)):
a 1e36-scaled `rate` per feed, `highPrecisionPrice.mulDiv(rate, SCALING_FACTOR)`, and one final
`mulDiv(10 ** this.decimals(), SCALING_FACTOR)`. The finding is marked Acknowledged ("Contract was
removed from the audit scope"), and the last `ChainlinkCompositeOracleProvider` in
`nutsfinance/tapio-eth` still multiplies `10**assetDecimals * 10**feed.decimals()` into the
inverted rate, so no protocol fix exists to adopt. The synthetic has no OpenZeppelin `Math`, so
`mulDiv` is written as checked `*` then `/` (an overflow reverts rather than wraps; the largest
intermediate here is about `5e71`). `decimals()` is added because the recommended return uses it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62663-flawed-precision-and-scaling-logic-in-price-mixbytes-none-nu.sol](patch/src/test/62663-flawed-precision-and-scaling-logic-in-price-mixbytes-none-nu.sol);
[test/62663-flawed-precision-and-scaling-logic-in-price-mixbytes-none-nu_patch.sol](test/62663-flawed-precision-and-scaling-logic-in-price-mixbytes-none-nu_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_borrow_is_1e18_times_too_big` (control, original code) | PASS: 1 unit of collateral mints `2.5e35` stable, `1e18` times the fair amount |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `price()` is `2.5e17`; `run()` reverts with `buggy borrow`; no stable issued |
| `test_patched_borrowMintsFairAmount` (functionality) | PASS: `decimals()` is 18, `price()` equals the reference fold, `borrow(1e18)` mints `2.5e17`, `borrow(4e18)` mints `1e18` |
| `test_patched_singleInvertedFeedIsFair` (functionality) | PASS: one inverted $2 feed prices at `5e17` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed oracle. "Go to the fix" stops on the second inverted feed's update,
where the accumulator is divided back to the 1e36 scale.

## How to reproduce

```bash
cd 62663-flawed-precision-and-scaling-logic-in-price-mixbytes-none-nu_exp
forge test -vv
```

`test_exploit_borrow_is_1e18_times_too_big` asserts the borrower holds `2.5e35` stable. `test_control_fixed_scale_borrows_fair_amount` asserts the fixed oracle returns `2.5e17` and the fixed lender mints that amount.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62663-flawed-precision-and-scaling-logic-in-price-mixbytes-none-nu.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/NUTS%20Finance/Tapio/README.md#4-flawed-precision-and-scaling-logic-in-price
- The audited `ChainlinkCompositeOracleProvider` was later removed from the Tapio scope. The synthetic keeps the inverted-feed arithmetic the report states, and the fixed fold is the report's recommended formula.

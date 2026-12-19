# Perennial: a negative Pyth exponent records 5e-5 as 5e5 and unlocks a 400,000 USDC borrow

> **Vulnerability classes:** vuln/arithmetic/decimal-mismatch · vuln/logic/price-calculation

> **Reproduction:** local synthetic, no fork. `_recordPrice` is the audited body. A feed of 5 with exponent -5 is stored as 5e5, and one collateral token borrows 400,000 USDC. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/24302-h-4-pythoracleif-priceexpo-is-less-than-0-wrong-prices-will.md -->
<!-- date: 2023-07 -->

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — 1 collateral token, fairly worth $0.00005, borrows 400,000 USDC |
| **Protocol** | Perennial V2 — `PythOracle._recordPrice` |
| **Vulnerable code** | multiply by `10^abs(expo)` even when `expo` is negative |
| **Bug class** | Exponent sign dropped → price inflated 10^10 |
| **Finding** | Sherlock 2023-07 Perennial · #24302 · panprog |
| **Report** | [sherlock-audit/2023-07-perennial-judging](https://github.com/sherlock-audit/2023-07-perennial-judging/issues/56) |

## Root cause

`_recordPrice` always multiplies the Pyth price by `10` raised to the absolute exponent:

```solidity
_prices[oracleVersion] = Fixed6Lib.from(price.price).mul(
    Fixed6Lib.from(SafeCast.toInt256(10 ** SafeCast.toUint256(price.expo > 0 ? price.expo : -price.expo)))
);
```

`Fixed6Lib.from` scales an integer by 1e6, and `mul` divides by 1e6, so the human value is `price * 10^|expo|`. For `price = 5` and `expo = -5` the true value is `5e-5`. The function stores `5e5`. That is a factor of `10^10`.

| | Fixed6 raw | Human price |
|---|---|---|
| Buggy record | 500,000e6 | 500,000 |
| Fair record | 50 | 0.00005 |

A lending pool that prices 1 collateral token at the recorded Fixed6, with an 80% LTV, authorizes `500,000 * 0.8 = 400,000` USDC. The fair cap is `0.00005 * 0.8 = 0.000040` USDC, which is 40 base units of a 6-decimal stablecoin.

## Attack path

```mermaid
flowchart TD
    A["Pool holds 400,000 USDC"] --> B["Oracle receives price 5 with exponent -5"]
    B --> C["abs expo multiplies, so 5e-5 is stored as 5e5"]
    C --> D["Recorded Fixed6 is 500,000e6"]
    D --> E["Fair Fixed6 of the same feed is 50"]
    E --> F["80 percent LTV of the inflated price allows 400,000 USDC"]
    F --> G["Borrower receives 400,000 USDC for 1 collateral token"]
```

## PoC

```bash
cd 24302-h-4-pythoracleif-priceexpo-is-less-than-0-wrong-prices-will_exp
forge test -vv
```

The exploit asserts the recorded raw price is `500_000e6`, the fair raw price is `50`, the ratio is `10_000_000_000`, and the attacker balance is `400_000e6` USDC. The control oracle divides when the exponent is negative. The same 400,000 USDC borrow reverts with `ltv`, and the only borrow that lands is 40 base units.

## Remediation

Keep the exponent. When it is negative, divide by `10^|expo|` instead of multiplying. The audited recommendation stores `price` and `expo` together and scales at the use site. Fixed in [equilibria-xyz/perennial-v2#53](https://github.com/equilibria-xyz/perennial-v2/pull/53).

## Fix

**Scale the recorded Pyth price by 10^(6+expo).** `_recordPrice` sets `expo6Decimal = 6 + expo` and multiplies the raw mantissa by `10^expo6Decimal`, dividing when that power is negative. `_prices` stays `mapping(uint256 => Fixed6)`, and `commit` / `recorded` are unchanged. This is the fix Equilibria shipped ([perennial-v2#53](https://github.com/equilibria-xyz/perennial-v2/pull/53)).

```diff
-    /// @notice Audited PythOracle._recordPrice (PythOracle.sol).
+    /// @notice Scale by 10^(6+expo), dividing when that power is negative (PR 53).
     function _recordPrice(uint256 oracleVersion, PythStructs.Price memory price) private {
-        // @> VULN: |expo| is always a multiplier, so a negative exponent inflates the price
-        _prices[oracleVersion] = Fixed6Lib.from(price.price).mul(
-            Fixed6Lib.from(SafeCast.toInt256(10 ** SafeCast.toUint256(price.expo > 0 ? price.expo : -price.expo)))
-        );
+        int256 expo6Decimal = 6 + int256(price.expo); // FIX: Fixed6's 6 decimals plus the Pyth exponent
+        if (expo6Decimal < 0) {
+            _prices[oracleVersion] = Fixed6.wrap(int256(price.price)).div(Fixed6Lib.from(SafeCast.toInt256(10 ** uint256(-expo6Decimal))));
+        } else {
+            _prices[oracleVersion] = Fixed6.wrap(int256(price.price)).mul(Fixed6Lib.from(SafeCast.toInt256(10 ** uint256(expo6Decimal))));
+        }
         _publishTimes[oracleVersion] = price.publishTime;
     }
```

**Why it stops the exploit.** The run commits price 5 with exponent -5. `6 + (-5)` is 1, so the stored Fixed6 raw value is `5 * 10^1 = 50` (human price 0.00005). `Exploit.run()` requires that raw value to be `500_000e6` and reverts with `buggy price` before `depositAndBorrow`. The same 400,000 USDC borrow against this feed reverts with `ltv`. The pool still holds `400_000e6` USDC and the attacker balance is 0. An honest borrow of the 80% cap, 40 base units, succeeds.

**Provenance.** [perennial-v2#53](https://github.com/equilibria-xyz/perennial-v2/pull/53) (arjun-io), cited by the sponsor on [Sherlock issue 56](https://github.com/sherlock-audit/2023-07-perennial-judging/issues/56). The judging recommendation stores `price` and `expo` together and scales at the use site. The shipped change converts at record time and leaves the `Fixed6` mapping in place. This file has no `UFixed6`, so `UFixed6Lib.from(10**n)` is written as `Fixed6Lib.from(int256(10**n))`, the same raw scale of `n * 1e6`, and `6 + expo` is added in `int256`. `PythOracleFixed` is the original control and is unchanged; it records the same raw values on the feeds these tests commit (5/−5 → 50, 5/2 → 500,000,000, 500/−8 → 5).

**Verified with Foundry.** The patched copy is [patch/src/test/24302-h-4-pythoracleif-priceexpo-is-less-than-0-wrong-prices-will.sol](patch/src/test/24302-h-4-pythoracleif-priceexpo-is-less-than-0-wrong-prices-will.sol). [test/24302-h-4-pythoracleif-priceexpo-is-less-than-0-wrong-prices-will_patch.sol](test/24302-h-4-pythoracleif-priceexpo-is-less-than-0-wrong-prices-will_patch.sol) runs the same `Exploit` against it.

```bash
cd 24302-h-4-pythoracleif-priceexpo-is-less-than-0-wrong-prices-will_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_negative_expo_borrows_400k` (control, original code) | PASS: recorded raw `500_000e6`, fair raw 50, ratio `10^10`, attacker holds `400_000e6` USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy price`; the 400,000 USDC borrow reverts with `ltv`; recorded raw 50; pool keeps `400000000000` base units; attacker balance 0 |
| `test_patched_fairPriceStillLends` (functionality) | PASS: expo −5 records 50 and lends 40; expo 2 records `500_000_000`; price 500 with expo −8 records 5; each matches `PythOracleFixed` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the multiply by `10^(6+expo)` that stores raw 50 for this feed.

## References

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/24302-h-4-pythoracleif-priceexpo-is-less-than-0-wrong-prices-will.md
- Judging issue: https://github.com/sherlock-audit/2023-07-perennial-judging/issues/56
- `_recordPrice`: https://github.com/sherlock-audit/2023-07-perennial/blob/main/perennial-v2/packages/perennial-oracle/contracts/pyth/PythOracle.sol#L202-L206

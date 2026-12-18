# ParaSpace — [H-09] UniswapV3 tokens of certain pairs will be wrongly valued

> **Vulnerability classes:** arithmetic/decimal-mismatch · false liquidation

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/15982-h-09-uniswapv3-tokens-of-certain-pairs-will-be-wrongly-value.md -->
<!-- date: 2022-11 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `severity/high` · `sector/dex` · `sector/lending` · `sector/oracle` · genome: `decimal-mismatch` · `variant` · `token-decimal-normalization`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — extreme price ratios zero `sqrtPriceX96`; healthy UniV3 LP falsely liquidatable |
| **Protocol** | [ParaSpace](https://code4rena.com/reports/2022-11-paraspace) |
| **Vulnerable code** | `UniswapV3OracleWrapper._getOracleData` same-decimal `sqrtPriceX96` branch |
| **Bug class** | Integer division truncates before fixed-point scale |
| **Finding** | Code4rena 2022-11-paraspace · #15982 (H-09) · reporter **Trust** |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Same-decimal branch: `sqrt(token0Price * 1e18 / token1Price) * 2^96 / 1e9`.
2. If `token1Price > token0Price * 1e18`, inner div is 0 → `sqrtPriceX96 = 0`.
3. Amount math treats position as pure amount0 → severe undervaluation → false liquidation.

---

## The vulnerable code

```solidity
oracleData.sqrtPriceX96 = uint160(
    (SqrtLib.sqrt(
        ((oracleData.token0Price * (10 ** 18)) / (oracleData.token1Price)) // @> VULN
    ) * 2 ** 96) / 1e9
);
// FIX: scale (e.g. multiply by 2**96) before the truncating division
```

---

## Diagrams

```mermaid
flowchart TD
    A["token1Price greater than token0Price times 1e18"] --> B["Inner ratio truncates to 0"]
    B --> C["sqrtPriceX96 is 0"]
    C --> D["getAmountsForLiquidity all amount0"]
    D --> E["Healthy LP under-valued"]
    E --> F["False liquidation"]
```

---

## Impact

Users holding UniV3 NFTs on extreme-ratio pairs can be liquidated while economically healthy.

## Remediation

Multiply by `2**96` (or use higher intermediate precision) **before** the division that can zero.

## Fix

**Scale the price ratio by 1e36 before dividing, and divide by 1e18 after the 2\*\*96 shift.**
The same-decimal branch computes `sqrt(token0Price * 1e36 / token1Price) * 2**96 / 1e18`
instead of `sqrt(token0Price * 1e18 / token1Price) * 2**96 / 1e9`: two expression lines and their
comment change, nothing else (structs, interface and the liquidity math are as before). This is the
fix ParaSpace shipped ([paraspace-core commit 1a2d7d1](https://github.com/parallel-finance/paraspace-core/commit/1a2d7d189e4baaa94af302b176f9dd2a750d0cbf)).

```diff
         if (oracleData.token1Decimal == oracleData.token0Decimal) {
-            // multiply by 10^18 then divide by 10^9 to preserve price in wei
+            // multiply by 10^36 then divide by 10^18 (sqrt of the 10^36) to preserve price in wei
             oracleData.sqrtPriceX96 = uint160(
                 (SqrtLib.sqrt(
-                    ((oracleData.token0Price * (10 ** 18)) / (oracleData.token1Price)) // @> VULN: truncates to 0 when token1Price > token0Price*1e18
-                ) * 2 ** 96) / 1e9
+                    ((oracleData.token0Price * (1E36)) / (oracleData.token1Price)) // FIX: 1e18 more precision before the division
+                ) * 2 ** 96) / 1E18 // FIX: sqrt(1e36) = 1e18 scale removed after the 2**96 shift
             );
```

**Why it stops the exploit.** The attack needs `sqrtPriceX96 = 0`, which happens when the inner
ratio truncates to 0. With token0 at 1e18 and token1 at 1e36 + 1, the patched ratio is
1e54 / (1e36 + 1) = 999999999999999999 instead of 0, so `sqrtPriceX96` is about 7.9e19. The
position is no longer read as pure token0: `getTokenPrice` returns about 1e42 instead of 1e24,
which is not below the 5e41 mid-range reference. The run's `require(buggyValue < correctValue)`
reverts with `should undervalue`, no debt is set and the position is never liquidated. A lender
holding 1e24 + 1 of debt (just above the vulnerable value) can no longer liquidate it.

**Provenance.** Trust's recommendation was to multiply by `2**96` before the division. ParaSpace
instead raised the pre-division scale from 1e18 to 1e36 and the post-shift divisor from 1e9 to
1e18 in all three decimal branches of `_getOracleData` (PR #289); the next commit
([c949d04](https://github.com/parallel-finance/paraspace-core/commit/c949d048de4a109c7b5850405e2fd36dac0ddd92))
merged the branches into one expression with the same 1e36 scale. The PoC models only the
same-decimal branch, so the patch applies the shipped change there. The shipped fix moves the
zero threshold from a 1e18 price ratio to 1e36 (18 more orders of magnitude); it does not remove
the truncation entirely.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/15982-h-09-uniswapv3-tokens-of-certain-pairs-will-be-wrongly-value.sol](patch/src/test/15982-h-09-uniswapv3-tokens-of-certain-pairs-will-be-wrongly-value.sol);
[test/15982-h-09-uniswapv3-tokens-of-certain-pairs-will-be-wrongly-value_patch.sol](test/15982-h-09-uniswapv3-tokens-of-certain-pairs-will-be-wrongly-value_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: oracle value 1e24 against a 5e41 mid-range value; debt set to 1e24 + 1, healthy position liquidated |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `should undervalue`; nothing liquidated, no debt; the pair is valued at 1e42 + 1e6 and `tryLiquidate` with 1e24 + 1 of debt returns false |
| `test_patched_ordinaryAndWidePairsStillPriced` (functionality) | PASS: a 1:1 pair and the report's WETH/BTT pair price as expected; a 1e30 price ratio (zero under the old formula) keeps its token1 value; liquidation still triggers once debt exceeds the value |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed wrapper. "Go to the fix" stops on the ratio that is now scaled by 1e36
before the division.

## Sources

- [AuditVault #15982](https://github.com/Auditware/AuditVault/blob/main/findings/15982-h-09-uniswapv3-tokens-of-certain-pairs-will-be-wrongly-value.md)
- [Code4rena 2022-11-paraspace](https://code4rena.com/reports/2022-11-paraspace)
- `code-423n4/2022-11-paraspace@c6820a2` `paraspace-core/contracts/misc/UniswapV3OracleWrapper.sol`

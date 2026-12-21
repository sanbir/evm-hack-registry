# Blueberry: `getRate()` ignores `szDecimals`, under-pricing spot assets 100x

> **Vulnerability classes:** vuln/oracle/spot-price · vuln/accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the `getRate()` spot-price scaling is reproduced **verbatim** (marked `@>`) with faithful minimal doubles (the Hyperliquid SPOT-PX precompile and a `value = quantity × rate` consumer); local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Blueberry-security-review_2025-04-30.md -->

## Root cause

`getRate()` reads a raw spot price from the Hyperliquid SPOT-PX precompile and scales it by a **fixed** `USDC_SPOT_SCALING = 10 ** (18 - 8)` — it assumes every asset's price carries exactly 8 meaningful decimals. In Hyperliquid the number of meaningful price decimals is `8 - szDecimals`, so any asset with `szDecimals > 0` is under-reported by exactly `10 ** szDecimals`. The vulnerable scaling line, reproduced verbatim:

```solidity
uint8 public constant USDC_SPOT_DECIMALS = 8;
uint256 public constant USDC_SPOT_SCALING = 10 ** (18 - USDC_SPOT_DECIMALS);

function getRate(uint32 spotMarket) public view override returns (uint256) {
    (bool success, bytes memory result) = SPOT_PX_PRECOMPILE_ADDRESS.staticcall(abi.encode(spotMarket));
    require(success, Errors.PRECOMPILE_CALL_FAILED());
@>  uint256 scaledRate = uint256(abi.decode(result, (uint64))) * USDC_SPOT_SCALING;
    return scaledRate;
}
```

The precompile result is multiplied only by the constant `USDC_SPOT_SCALING`. There is no per-asset `szDecimals` term, so the meaningful-decimals difference is silently dropped and the returned rate is wrong for every asset whose `szDecimals` is non-zero.

## Why it's exploitable here

Following the finding's worked example — token **HFUN** with `szDecimals = 2`, whose precompile price `cast call 0x…0808 …0001` returns `37073000` (i.e. **$37.073**, with `8 - szDecimals = 6` meaningful decimals):

1. `getRate(HFUN)` computes `37073000 * 1e10 = 0.37073e18`, so the protocol reads the price as **$0.37073** instead of the true **$37.073** — a `10 ** szDecimals = 100x` under-report.
2. A protocol valuing a real **1000-HFUN** position through this rate books it at `1000 * 0.37073 = $370.73` instead of the true `1000 * 37.073 = $37,073`.
3. The gap is a **$36,702.27** accounting error per 1000 HFUN. Any market that prices collateral, debt, or redemptions through this oracle now runs on figures 100x off — an attacker can transact against the mispriced asset (over-borrow, under-collateralize, or extract mispriced value) and drain honest depositors' liquidity.

The PoC reads the buggy rate, derives the correct rate using the finding's own recommended fix (`… * USDC_SPOT_SCALING * 10 ** szDecimals`), and asserts the position is under-valued by exactly the `100x` factor, recording the `$36,702.27` value-at-risk as the concrete accounting harm.

## Attack path

```mermaid
flowchart TD
  S0["Fixed 8-decimal scaling factor"]
  S1["Returns the under-scaled rate"]
  S2["Consumer holds oracle handle"]
  S3["Consumer constructor takes oracle"]
  S4["Wire vulnerable oracle in"]
  H["Position under-valued 100x — $36,702.27 accounting error"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b…`:

1. **L78** — Fixed 8-decimal scaling factor: Root cause: getRate() scales the raw precompile price by a fixed 10**(18-8), ignoring szDecimals, so HFUN (szDecimals=2) is under-reported 100x.
2. **L79** — Returns the under-scaled rate: The mis-scaled rate is returned to every caller, so all downstream USD valuations inherit the same 100x under-report.
3. **L87** — Consumer holds oracle handle: Setup: the OracleConsumer keeps an immutable reference to the spot-price oracle it will query for position values.
4. **L89** — Consumer constructor takes oracle: Setup: the consumer is deployed with the address of the vulnerable Blueberry spot oracle under test.
5. **L90** — Wire vulnerable oracle in: Setup: the buggy getRate() oracle is stored in the consumer, so every valueOf() call routes through the mis-scaling.
6. **L93** — Value a position with bad rate: valueOf() multiplies a 1000-HFUN position by the buggy rate, pricing it at $370.73 instead of $37,073 — a 100x under-valuation.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 61478-h-01-getrate-ignores-szdecimals-pashov-audit-group-none-blue_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **the HFUN rate and a 1000-HFUN position are under-reported by exactly 100x, a $36,702.27 misvaluation**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Scale the spot rate by the market's `szDecimals`.** `getRate()` now multiplies the precompile price by `10 ** szDecimals[spotMarket]` as well as `USDC_SPOT_SCALING`. The PoC oracle keeps `getRate(uint32)`; `szDecimals` is stored per market at construction. `Exploit.run()` is unchanged.

```diff
     uint8 public constant USDC_SPOT_DECIMALS = 8;
     uint256 public constant USDC_SPOT_SCALING = 10 ** (18 - USDC_SPOT_DECIMALS);
 
-    constructor(address precompile_) {
+    mapping(uint32 => uint8) public szDecimals;
+
+    constructor(address precompile_, uint32 spotMarket_, uint8 szDecimals_) {
         SPOT_PX_PRECOMPILE_ADDRESS = precompile_;
+        szDecimals[spotMarket_] = szDecimals_;
     }
 
     function getRate(uint32 spotMarket) public view override returns (uint256) {
         (bool success, bytes memory result) = SPOT_PX_PRECOMPILE_ADDRESS.staticcall(abi.encode(spotMarket));
         require(success, Errors.PRECOMPILE_CALL_FAILED());
-        uint256 scaledRate = uint256(abi.decode(result, (uint64))) * USDC_SPOT_SCALING; // @> VULN: scales by a FIXED 8-decimal factor, ignoring the asset's szDecimals; HFUN (szDecimals=2) is under-reported by 10**2 = 100x
+        uint256 scaledRate = uint256(abi.decode(result, (uint64))) * USDC_SPOT_SCALING * (10 ** szDecimals[spotMarket]); // FIX: apply the market's szDecimals, as Blueberry did in commit 289307e
         return scaledRate;
     }
```

**Why it stops the exploit.** `run()` still calls `getRate(HFUN)` with the raw precompile price `37073000`. The patched scaling returns `37.073e18` instead of `0.37073e18`, and `valueOf()` prices the 1000-HFUN position at `$37,073` instead of `$370.73`. The check that the observed rate is 100x too small then reverts with `rate not underpriced by szDecimals factor`, the run is rolled back, and the sink holds `0` USD.

**Provenance.** This is the scaling Blueberry shipped ([commit 289307e](https://github.com/Blueberryfi/blueberry-v2-contracts/commit/289307e85222af1c59a628aea19c29d789baa41e)): `getRate` multiplies by `USDC_SPOT_SCALING * (10 ** szDecimals)`. The protocol also changed the signature to `getRate(uint32 spotMarket, uint8 szDecimals)` and updated `tvl()` and the router to pass `details.szDecimals`. Pashov H-01 had recommended looking the asset up by index and multiplying by `10 ** details.szDecimals`. This PoC's oracle has `getRate(uint32)` and no `AssetDetails`, so the patch keeps that interface, stores `szDecimals` per market at construction, and applies the same `10 ** szDecimals` factor. The patched `Exploit` constructor registers HFUN's `szDecimals = 2`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61478-h-01-getrate-ignores-szdecimals-pashov-audit-group-none-blue.sol](patch/src/test/61478-h-01-getrate-ignores-szdecimals-pashov-audit-group-none-blue.sol); [test/61478-h-01-getrate-ignores-szdecimals-pashov-audit-group-none-blue_patch.sol](test/61478-h-01-getrate-ignores-szdecimals-pashov-audit-group-none-blue_patch.sol) runs the same `Exploit.run()` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_getRate_ignores_szDecimals_underprices_100x` (control, original code) | PASS: `getRate` returns `0.37073e18`; 1000 HFUN valued at `$370.73`; `$36,702.27` recorded at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `rate not underpriced by szDecimals factor`; `getRate` returns `37.073e18`; sink holds `0` |
| `test_patched_getRateAndValueOfStillWork` (honest pricing) | PASS: HFUN (`szDecimals = 2`) rates at `37.073e18`; a `szDecimals = 0` market keeps 8-decimal scaling (`0.10845e18`) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed oracle. "Go to the fix" stops on the `getRate()` scaling line that now multiplies by `10 ** szDecimals`.

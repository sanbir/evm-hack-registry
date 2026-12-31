# Xave Finance FXPool — targetSwap prices an exact-out buy from the token count, not its USD value

> **Vulnerability classes:** vuln/defi/swap-pricing-inconsistency · vuln/arithmetic/unit-mismatch · vuln/defi/flash-loan-amplified
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Polygon at block 98,643,267 and `[PASS] testExploit` plus `[PASS] testControl_ConsistentRoundTripNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **16,979.541156 USDC** drained from the HLP/tagPHP-USDC FXPool (incident A). The same day a second FXPool (XSGD:USDC) was drained for ~32,476 USDC the same way, ~$49.5K total; this PoC reproduces incident A. The seedless Playground nets the same 16,979.541156 USDC. |
| **Vulnerable contract** | FXPool HLP/tagPHP-USDC [`0x6156f030B877344470BAC075a708d7E27602cc17`](https://polygonscan.com/address/0x6156f030B877344470BAC075a708d7E27602cc17) — its `originSwap`/`targetSwap` run in the external `Swaps` library [`0x3e24458059c4a06d82c9dfc4880f00194718754c`](https://polygonscan.com/address/0x3e24458059c4a06d82c9dfc4880f00194718754c), which the pool delegatecalls and which holds the faulty `targetSwap` (neither is verified on Polygonscan; the library's source is public in Xave's repository) |
| **Victim** | The FXPool's liquidity providers |
| **Attack tx** | [`0x815a363ba0bf95cbce1634dd5b7e611e26696d2b6ed5ba92d19e2bde8c79d116`](https://polygonscan.com/tx/0x815a363ba0bf95cbce1634dd5b7e611e26696d2b6ed5ba92d19e2bde8c79d116) |
| **Chain / block / date** | Polygon / fork block **98,643,267** (parent of the exploit tx 98,643,268) / 2026-12-07 |

## TL;DR

When tagPHP is bought with USDC, the `targetSwap` of Xave's FXPool runs the pricing curve on the number of tokens bought instead of their USD value. The pool charges less USDC for the tokens than its `originSwap` pays when they are sold straight back, so a buy-then-sell round trip gains USDC.

The FXPool is a DFX-style AMM with two swap entry points: `originSwap` (you fix the amount **in** and receive a computed amount out) and `targetSwap` (you fix the amount **out** and pay a computed amount in).

Both directions use the same curve and the same Chainlink rate; only `targetSwap` feeds the curve an amount in the wrong unit. On the live pre-exploit state of the HLP/tagPHP-USDC pool, a `targetSwap` that **buys** 2,000,000 tagPHP costs 28,973.01 USDC, about **92.9%** of the 31,184.22 USDC the tokens are worth at the oracle rate, while an `originSwap` **selling** the same tagPHP back pays 31,157.70 USDC. A zero-size-change round trip — buy exactly `N` tagPHP with `targetSwap`, then sell `N` tagPHP back with `originSwap` — therefore returns more USDC than it spent. Every call is permissionless, so the attacker flash-borrows 300,000 USDC from the Balancer V2 Vault (no fee), runs the round trip 20 times in a Solidity loop, repays the loan, and keeps the USDC difference.

Reproduction: one flash-loaned run of 20 round trips of 2,000,000 tagPHP nets **16,979.541156 USDC** after the 300,000 USDC loan is repaid in full. A control that does not use `targetSwap` (`originSwap` for both legs) only pays the pool's fee and curvature and *loses* 0.10 USDC — so the mispriced `targetSwap` leg is the entire source of the gain.

## The call

The pool does not hold the swap code: it delegatecalls the external library `Swaps` (`0x3e24458059c4a06d82c9dfc4880f00194718754c`). Neither contract is verified on Polygonscan, but the library's source is public in Xave's own repository ([xave-finance/amm-v1](https://github.com/xave-finance/amm-v1/blob/915cdcd675bce65e6ec77d858be56c548806e31f/contracts/Swaps.sol), `contracts/Swaps.sol` at commit `915cdcd`; a copy is in [patch/original/](patch/original/)) and compiles to the deployed library byte for byte, as [patch/build-runtime.py](patch/build-runtime.py) checks. From that source, `Swaps.targetSwap()` and its helper `Swaps.getTargetSwapData()` (the `@>` notes are added):

```solidity
// Swaps.targetSwap()
// curve.assets[1].addr = quoteCurrency
// no variable assignment due to stack too deep
if (curve.assets[1].addr == _o.addr) {
    _targetAmount = _targetAmount.mul(1e8).div(Assimilators.getRate(_t.addr));
}

(int128 _amt, int128 _oGLiq, int128 _nGLiq, int128[] memory _oBals, int128[] memory _nBals) =
    getTargetSwapData(curve, _t.ix, _o.ix, _t.addr, _recipient, _targetAmount);

_amt = CurveMath.calculateTrade(curve, _oGLiq, _nGLiq, _oBals, _nBals, _amt, _o.ix);   // @> the curve runs on a token count

// If the origin is the quote currency (i.e. usdc)
// we need to make sure to massage the _amt too

// curve.assets[1].addr = quoteCurrency
if (curve.assets[1].addr == _o.addr) {
    _amt = _amt.mul(Assimilators.getRate(_t.addr).divu(1e8));   // @> the rate is applied to the curve's output only
}

// ...

// Swaps.getTargetSwapData()
int128 _bal;
(amt_, _bal) = Assimilators.outputRawAndGetBalance(_assim, _recipient, _amt);

oBals_[i] = _bal.sub(amt_);   // @> the balance before the trade is rebuilt from the token count
nBals_[i] = _bal;
```

When USDC pays, `targetSwap()` first divides the target amount by the oracle rate, because the tagPHP assimilator multiplies by the rate again before it transfers. The amount the assimilator reports back is then the token count (2,000,000), not its USD value (31,184.22 at the oracle's 0.01559211), while the balance it reports is in USD. `getTargetSwapData()` adds that amount back to get the balance before the trade, so the curve starts from a pool that seems to hold 2,249,941 USD of tagPHP (the real tagPHP side is about 281,125 USD, next to 54,151.52 USDC) and prices the buy as a trade out of that imaginary surplus. Multiplying the curve's output by the rate afterwards scales the result but does not undo the wrong starting point.

The attacker's round trip, as the PoC makes it (`other` is tagPHP):

```solidity
// Buy exactly loopTarget tagPHP, paying USDC at the targetSwap (exact-out) price.
IFXPool(pool).targetSwap(address(USDC), other, type(uint256).max, loopTarget, dl);   // @> costs ~92.9% of the oracle value
// Sell the same tagPHP straight back for USDC at the originSwap (exact-in) price.
IFXPool(pool).originSwap(other, address(USDC), loopTarget - 1, 0, dl);               // @> pays ~99.9% of the oracle value
```

`originSwap()` runs the same `CurveMath.calculateTrade()` on an input that is valued in USD, so it pays close to the oracle value for the tokens `targetSwap()` sold too cheaply. On the first pass the buy costs 28,973.01 USDC and the sale returns 31,157.70 USDC, a gain of 2,184.68 USDC, and the pool's tagPHP balance is back where it started, so the pass can be repeated; the flash loan only supplies the USDC working capital. Twenty passes take 16,979.541156 USDC out of the pool's 54,151.521077 USDC.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant B as Balancer
    participant P as FXPool
    A->>B: flash loan 300000 USDC no fee
    loop 20 round trips
        A->>P: targetSwap buy 2000000 PHP underpriced
        A->>P: originSwap sell PHP near oracle value
    end
    A->>B: repay flash loan
    A->>A: keep USDC difference
```

## Fix

**Value an exact-out buy in numeraire before the curve math, not after.** The swap code is the external library `Swaps` (`0x3e24458059c4a06d82c9dfc4880f00194718754c`), which the pool delegatecalls. For an exact-out swap paid in the quote currency (USDC → tagPHP), `targetSwap()` first divides the target amount by the oracle rate, because the base-token assimilator multiplies by the rate again before it transfers. What the assimilator hands back is then the token count (2,000,000), not its USD value (31,184.22 at the oracle's 0.01559211), and the original code ran the curve on that number and multiplied the curve's *output* by the rate afterwards. The patch converts the amount to USD where it is read, before the balances and `CurveMath.calculateTrade()` are built on it, and removes the later rescale. `viewTargetSwap()` gets the same two edits, so the quote stays equal to what the swap charges. Nothing else changes: no storage, no interface, and `originSwap()` and the exact-out path that pays with the base token run the same code as before.

```diff
 function targetSwap(...) external returns (uint256 oAmt_) {
     ...
         if (curve.assets[1].addr == _o.addr) {
             _targetAmount = _targetAmount.mul(1e8).div(Assimilators.getRate(_t.addr));
         }

         (int128 _amt, int128 _oGLiq, int128 _nGLiq, int128[] memory _oBals, int128[] memory _nBals) =
             getTargetSwapData(curve, _t.ix, _o.ix, _t.addr, _recipient, _targetAmount);

         _amt = CurveMath.calculateTrade(curve, _oGLiq, _nGLiq, _oBals, _nBals, _amt, _o.ix);
 
-        // If the origin is the quote currency (i.e. usdc)
-        // we need to make sure to massage the _amt too
-
-        // curve.assets[1].addr = quoteCurrency
-        if (curve.assets[1].addr == _o.addr) {
-            _amt = _amt.mul(Assimilators.getRate(_t.addr).divu(1e8));
-        }
-
         _amt = _amt.us_mul(ONE + curve.epsilon);
 
         oAmt_ = Assimilators.intakeNumeraire(_o.addr, _amt);
 ...
 function getTargetSwapData(...) private returns (...) {
     ...
                 int128 _bal;
                 (amt_, _bal) = Assimilators.outputRawAndGetBalance(_assim, _recipient, _amt);
 
+                // Quote origin (_outputIx == 1): targetSwap divided _amt by the rate, so amt_ is
+                // in base-token units. Value it in numeraire here, before the balances, the
+                // liquidity and the curve math are built on it.
+                if (_outputIx == 1) {
+                    uint256 _rate = Assimilators.getRate(_assim);
+                    amt_ = amt_.mul(_rate.divu(1e8));
+                }
+
                 oBals_[i] = _bal.sub(amt_);
                 nBals_[i] = _bal;
```

**Why it stops the exploit.** `getTargetSwapData()` rebuilds the pool's balance before the trade as "balance after the transfer, minus `amt_`". With `amt_` equal to the token count, the curve started from a pool that seemed to hold 2,249,941 USD of tagPHP (the real tagPHP side is 18,029,941 tokens, about 281,125 USD, next to 54,151.52 USDC) and priced the buy as a trade out of that imaginary surplus. The result, scaled by the rate, was 28,973.01 USDC for tokens worth 31,184.22 at the oracle, and `originSwap()`, which values its input correctly, paid 31,157.70 USDC for the same tokens: 2,184.68 USDC on the first round trip, 16,979.54 over the 20. With the conversion done first, the same buy costs 31,186.61 USDC and the sale returns 31,186.54, so each trip loses 0.06 USDC in fees. After 20 trips the attack contract is 1.25 USDC short of the 300,000 USDC it borrowed, the repayment to the Balancer Vault reverts with `ERC20: transfer amount exceeds balance`, and the whole transaction is rolled back. The pool keeps its 54,151.521077 USDC.

**Provenance.** The cause is the one SlowMist's alert names, as relayed by [ChainCatcher](https://www.chaincatcher.com/article/2311204): the pool prices the same amount of PHP on curves that are not inverses of each other, so `originSwap` pays out at oracle parity. No statement or fixed contract from Xave was found, so the code change is ours. It follows the direction the upstream code base took: in DFX's [protocol-v2](https://github.com/dfx-finance/protocol-v2/blob/main/src/Swaps.sol) `targetSwap` has no rate rescale and the assimilator returns the USD value directly. Here the assimilators are separate deployed contracts, so the conversion is done inside `Swaps` and the pre-division that makes the assimilator transfer the right token count stays. The library's source is public in Xave's own repository ([xave-finance/amm-v1](https://github.com/xave-finance/amm-v1/blob/915cdcd675bce65e6ec77d858be56c548806e31f/contracts/Swaps.sol), MIT), and that source compiles to the deployed library byte for byte, although neither the pool nor the library is verified on Polygonscan. The two directions share one curve, and `targetSwap` feeds it an amount in the wrong unit, so a price band against the oracle would cap the loss per swap but leave that mispricing in place.

**Verified with Foundry.** [patch/build-runtime.py](patch/build-runtime.py) compiles the published sources ([patch/original/](patch/original/): commit `915cdcd` of the repository, from the day the library was deployed, plus OpenZeppelin 3.3.0; solc 0.7.3, 200 optimizer runs) and checks that they reproduce the deployed runtime byte for byte, metadata hash included (the one thing it fills in is the library's own address in its call guard, which a library writes into its code at deployment). It then compiles [patch/src/contracts/Swaps.sol](patch/src/contracts/Swaps.sol) into [patch/runtime/0x3e24458059c4a06d82c9dfc4880f00194718754c.hex](patch/runtime/0x3e24458059c4a06d82c9dfc4880f00194718754c.hex), which [test/XaveFinanceFXPool_patch.sol](test/XaveFinanceFXPool_patch.sol) etches over the library before running the Playground exploit ([test/2026-12-XaveFinanceFXPool.sol](test/2026-12-XaveFinanceFXPool.sol)). The full diff is [patch/fix.diff](patch/fix.diff). From this folder:

```bash
python3 patch/build-runtime.py
bash ../_shared/run-poc/run_poc.sh 2026-12-XaveFinanceFXPool_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_roundTripDrainsPool` (control, original code) | PASS: the attacker nets 16,979.541156 USDC; pool USDC 54,151.521077 → 37,171.979921 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ERC20: transfer amount exceeds balance` when the flash loan is repaid; the attacker holds 0 USDC; the pool keeps 54,151.521077 USDC and 18,029,941.01 tagPHP |
| `test_patched_roundTripOnlyPaysTheFee` (root cause) | PASS: the same 20 round trips with the trader's own capital gain 16,979.541156 USDC on the original library and lose 1.247480 USDC on the patched one; the pool ends at 54,152.768557 USDC |
| `test_patched_exactOutBuyMatchesOriginSwapCurve` (functionality) | PASS: buying 100,000 tagPHP costs 1,559.330319 USDC (original: 1,527.085826), exactly the `viewTargetSwap` quote; `originSwap` gives 99,999.99992 tagPHP for that USDC (original: 97,932.16 for its price); the buyer receives the tokens |
| `test_patched_otherSwapPathsUnchanged` (functionality) | PASS: `originSwap` in both directions and `targetSwap` tagPHP → USDC return the same amounts, to the wei, before and after the patch |

The EVM Playground above has no **Patched** mode for this hack: the pool and its `Swaps` library are not verified on Polygonscan, so the Playground has no source view of them to show and recompile.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-XaveFinanceFXPool_exp -vv
```

`testExploit` asserts the attacker nets ~16,978 USDC (measured 16,979.541156). `testControl_ConsistentRoundTripNoProfit` runs a round trip without `targetSwap` (`originSwap` for both legs) and asserts it loses money, isolating the mispriced `targetSwap` leg as the sole source of profit.

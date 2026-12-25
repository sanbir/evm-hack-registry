# Xave Finance FXPool — originSwap and targetSwap are priced independently, so a buy-then-sell round trip skims a spread

> **Vulnerability classes:** vuln/defi/swap-pricing-inconsistency · vuln/oracle/no-deviation-guard · vuln/defi/flash-loan-amplified
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Polygon at block 98,643,267 and `[PASS] testExploit` plus `[PASS] testControl_ConsistentRoundTripNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **16,979.541156 USDC** drained from the HLP/tagPHP-USDC FXPool (incident A). The same day a second FXPool (XSGD:USDC) was drained for ~32,476 USDC the same way, ~$49.5K total; this PoC reproduces incident A. The seedless Playground nets the same 16,979.541156 USDC. |
| **Vulnerable contract** | FXPool HLP/tagPHP-USDC [`0x6156f030B877344470BAC075a708d7E27602cc17`](https://polygonscan.com/address/0x6156f030B877344470BAC075a708d7E27602cc17) (unverified; driven through its `originSwap`/`targetSwap` selectors) |
| **Victim** | The FXPool's liquidity providers |
| **Attack tx** | [`0x815a363ba0bf95cbce1634dd5b7e611e26696d2b6ed5ba92d19e2bde8c79d116`](https://polygonscan.com/tx/0x815a363ba0bf95cbce1634dd5b7e611e26696d2b6ed5ba92d19e2bde8c79d116) |
| **Chain / block / date** | Polygon / fork block **98,643,267** (parent of the exploit tx 98,643,268) / 2026-12-07 |

## TL;DR

Xave's FXPool is a DFX-style AMM. Each swap leg is priced from the pool's instant token balances combined with a Chainlink parity reference, and the pool exposes two entry points: `originSwap` (you fix the amount **in** and receive a computed amount out) and `targetSwap` (you fix the amount **out** and pay a computed amount in). The two directions are priced independently and nothing ties them together — there is no bid/ask spread check and no deviation or TWAP guard asserting that buying a token and selling it straight back cannot be profitable.

On the live pre-exploit state of the HLP/tagPHP-USDC pool the two prices disagree: a `targetSwap` that **buys** tagPHP costs about **92.9%** of what an `originSwap` **selling** the same tagPHP back pays out. A zero-size-change round trip — buy exactly `N` tagPHP with `targetSwap`, then sell `N` tagPHP back with `originSwap` — therefore returns more USDC than it spent. Every call is permissionless, so the attacker flash-borrows 300,000 USDC from the Balancer V2 Vault (no fee), runs the round trip 20 times in a Solidity loop to skim the spread each pass, repays the loan, and keeps the USDC difference.

Reproduction: one flash-loaned run of 20 round trips of 2,000,000 tagPHP nets **16,979.541156 USDC** after the 300,000 USDC loan is repaid in full. A price-**consistent** control that buys and sells through the same direction (`originSwap` both legs) only pays the pool's fee and curvature and *loses* 0.10 USDC — so the cross-direction pricing inconsistency is the entire source of the gain.

## The call

The pool's source is unverified, but its behaviour is driven entirely through the two swap selectors, and the attacker's round trip is the exploited mechanism:

```solidity
// Buy exactly loopTarget tagPHP, paying USDC at the targetSwap (exact-out) price.
IFXPool(pool).targetSwap(USDC, PHP, type(uint256).max, loopTarget, dl);   // @> costs ~92.9% of parity
// Sell the same tagPHP straight back for USDC at the originSwap (exact-in) price.
IFXPool(pool).originSwap(PHP, USDC, loopTarget - 1, 0, dl);               // @> pays out near the parity ceiling
```

`targetSwap` prices the buy and `originSwap` prices the sell off the same balances and parity oracle, but with no assertion that the two round-trip to a loss. Because the buy leg is charged below what the sell leg pays, each pass nets a positive USDC spread; borrowing the working capital with a flash loan lets the attacker size the loop up until the pool's reserves move, which is exactly the realized drain.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant B as Balancer
    participant P as FXPool
    A->>B: flash loan 300000 USDC no fee
    loop 20 round trips
        A->>P: targetSwap buy 2000000 PHP cheap
        A->>P: originSwap sell PHP dear
    end
    A->>B: repay flash loan
    A->>A: keep USDC spread
```

## Fix

**Tie the two swap directions together so a zero-size-change round trip can never be profitable.** The pricing per leg is fine in isolation; what is missing is a cross-direction consistency guard. The smallest conceptual fix is a deviation check in the shared price path: compute the leg's effective execution price and revert if it deviates from the Chainlink parity reference by more than a tolerance strictly smaller than the swap fee. With both the buy and the sell pinned to within `tolerance` of the same reference, a buy-then-sell round trip can move at most `2 * tolerance`, which is dominated by the round-trip fee, so the spread the attacker skimmed disappears.

```diff
 function _drySwap(address origin, address target, uint256 amount, bool exactOut)
     internal view returns (uint256 computed)
 {
     computed = _price(origin, target, amount, exactOut);   // instant-balance + parity pricing
+    // Cross-direction guard: the executed price must not stray from the parity
+    // reference by more than `maxDeviation`, which is set below the swap fee.
+    uint256 ref = _parityPrice(origin, target);            // Chainlink parity reference
+    uint256 exec = _effectivePrice(amount, computed, exactOut);
+    require(_within(exec, ref, maxDeviation), "price out of band");
 }
```

**Why it stops the exploit.** The drain depends on `targetSwap` charging ~92.9% of what `originSwap` pays. Once both legs must execute within `maxDeviation < fee` of the shared parity reference, the buy can no longer be ~7% cheaper than the sell; the best a round trip can do is lose the fee, exactly like the negative-control test. A deviation/TWAP guard (or an explicit bid/ask spread floor) is the standard mitigation for parity-referenced AMMs and is what later DFX-family pools adopted.

> **Note.** The FXPool contract is unverified on Polygonscan, so the diff above is the recommended shape of the one-point fix, not source the project is known to have shipped. The PoC reproduces the loss purely through the pool's `originSwap`/`targetSwap` selectors, so it does not depend on the source being available.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-XaveFinanceFXPool_exp -vv
```

`testExploit` asserts the attacker nets ~16,978 USDC (measured 16,979.541156). `testControl_ConsistentRoundTripNoProfit` runs a price-consistent round trip (`originSwap` for both legs) and asserts it loses money, isolating the targetSwap/originSwap inconsistency as the sole source of profit.

# Berabot: a path longer than two tokens quotes every hop with the original amountIn

> **Vulnerability classes:** `vuln/logic/price-calculation` · `vuln/defi/slippage`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45354-h-01-berabotrouter-calculation-for-paths-longer-than-two-is.md -->
<!-- date: 2025-01 -->

**AuditVault taxonomy:** `severity/high` · `platform/shieldify` · `sector/dex`

## Key info

| Field | Value |
|---|---|
| **Loss** | 1 WETH taken by the first pair. The user receives 996995029979775550 wei of DAI, about 0.997, instead of 1949209071948685202240 wei, about 1949.209 DAI |
| **Vulnerable contract** | `BerabotRouter._executeV2Swap` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Multi-hop swap never replaces `amountIn` with the previous `amountOut` |

## TL;DR

`_executeV2Swap` loops over `path` but passes the original `amountIn` into `_calculateAmountOut` on every hop. WETH to DOGE is quoted correctly. DOGE to DAI is quoted as if 1 WETH of DOGE arrived, so the router asks the second pair for about 0.997 DAI. The pair accepts it, because the real DOGE input is much larger. The user spent 1 WETH. A router that writes `amountOut` back into the next input pays the full quote, 1949.209 DAI.

## Background

Shieldify's Berabot review, January 2025, H-01. BerabotRouter mirrors a Uniswap V2 router. A path such as WETH, DOGE, DAI is meant to chain the output of one pair into the input of the next. The published fix keeps a `_amountIn` local and sets `_amountIn = amountOut` at the end of the loop. The team marked the issue fixed.

## The vulnerable code

```solidity
amountOut = _calculateAmountOut(reserveIn, reserveOut, amountIn, _router);
// @> VULN: every hop quotes with the original amountIn, not the previous hop's amountOut
```

The recommended change from the report:

```diff
- amountOut = _calculateAmountOut(reserveIn, reserveOut, amountIn, _router);
+ amountOut = _calculateAmountOut(reserveIn, reserveOut, _amountIn, _router);
  Pair(pair).swap(...);
+ _amountIn = amountOut;
```

## Root cause

`amountIn` is the function argument. The loop assigns `amountOut` but never feeds it into the next iteration. Hop 0 is accidentally correct. Every later hop prices a different pair with the first token's input amount.

## Preconditions

- Two V2 pairs exist: WETH/DOGE with reserves 100 and 200000, and DOGE/DAI with reserves 200000 and 200000. Fee is 0.3 percent.
- The caller swaps 1 WETH along a path of length 3 and does not set an `amountOutMin` high enough to revert the dust output. With a correct minimum the same bug reverts the swap instead of underpaying.

## Attack walkthrough

1. The chained quote, which does replace the input, returns 1949209071948685202240 wei of DAI.
2. The router pulls 1 WETH into the first pair and quotes hop 1 with that 1 WETH.
3. Hop 2 still uses 1 WETH against the DOGE/DAI reserves. `amountOut` is 996995029979775550 wei.
4. The second pair's K check passes because the DOGE that actually arrived is the hop-1 output, not 1 wei-unit. The user is paid the dust.
5. The control router chains `amountOut` into the next input and pays the full quote.

## Diagrams

```mermaid
flowchart TD
    A["User swaps 1 WETH along WETH, DOGE, DAI"] --> B["Hop 1 quotes DOGE out from 1 WETH"]
    B --> C["DOGE is sent to the second pair"]
    C --> D["VULN hop 2 still quotes with 1 WETH"]
    D --> E["User receives about 0.997 DAI"]
    E --> F["First pair keeps the 1 WETH"]
    B --> G["Control feeds hop-1 output into hop 2"]
    G --> H["User receives about 1949 DAI"]
```

## Impact

The first pair's WETH balance rises by 1 WETH. The user receives 996995029979775550 wei of DAI. The fair multi-hop output on these reserves is 1949209071948685202240 wei. The difference stays in the pairs. If the caller had set `amountOutMin` to the fair quote, the swap would revert and the path would be unusable, which is the failure mode the report describes.

## Remediation

Track `_amountIn`, pass it to `_calculateAmountOut`, and set `_amountIn = amountOut` after each hop.

## Fix

**Feed each hop's amountOut into the next hop's input.** `_executeV2Swap` gets a running
`_amountIn` local that starts at `amountIn`, quotes every hop with it, and is set to `amountOut`
after each pair swap. Nothing else changes: the router has the same storage, the same external
functions and the same single-hop behaviour.

```diff
         address _router = router;
+        uint256 _amountIn = amountIn; // FIX: running input, starts at the first hop's amountIn
         for (uint256 i = 0; i < path.length - 1; i++) {
             address tokenIn = path[i];
             address tokenOut = path[i + 1];
 
             address pair = _calculatePairAddress(tokenIn, tokenOut, _router);
             if (pair.code.length == 0) revert PairDoesNotExist();
 
             (uint256 reserveIn, uint256 reserveOut, bool zeroForOne) =
                 _getReservesAndDirection(pair, path[i], path[i + 1]);
 
-            // @> VULN: every hop quotes with the original amountIn, not the previous hop's amountOut
-            amountOut = _calculateAmountOut(reserveIn, reserveOut, amountIn, _router);
+            // FIX: every hop quotes with the tokens that actually arrived from the previous hop
+            amountOut = _calculateAmountOut(reserveIn, reserveOut, _amountIn, _router);
 
             address to = i < path.length - 2 ? _calculatePairAddress(tokenOut, path[i + 2], _router) : address(this);
 
             Pair(pair).swap(zeroForOne ? 0 : amountOut, zeroForOne ? amountOut : 0, to, new bytes(0));
+            _amountIn = amountOut; // FIX: this hop's output is the next hop's input
         }
     }
```

**Why it stops the exploit.** The harm is hop 2 being priced with 1 WETH instead of the DOGE that
reached the second pair. With the fix, hop 1 sends 1974316068794122597700 wei of DOGE to the
DOGE/DAI pair, `_amountIn` takes that value, and hop 2 asks for 1949209071948685202240 wei of DAI,
exactly the chained `quote()`. The trader is paid the full output instead of 996995029979775550
wei. The run's check that it received dust (`gotDai * 1_000 < fairDai`) then reverts with
`dust out`, the whole run is rolled back, the trader keeps its 1 WETH and the first pair keeps
100 WETH.

**Provenance.** Shieldify's recommendation for H-01 in the
[Berabot security review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Berabot-Security-Review.md),
applied verbatim. The team marked the issue Fixed, but the report's "Fixes Review Commit Hash" is
empty and the `berabot-product/contract` repository is not public, so the shipped code could not
be compared. The Background section above calls this "the published fix"; what is published is the
recommendation, not a fix commit.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45354-h-01-berabotrouter-calculation-for-paths-longer-than-two-is.sol](patch/src/test/45354-h-01-berabotrouter-calculation-for-paths-longer-than-two-is.sol);
[test/45354-h-01-berabotrouter-calculation-for-paths-longer-than-two-is_patch.sol](test/45354-h-01-berabotrouter-calculation-for-paths-longer-than-two-is_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_multihop_pays_dust_and_keeps_weth` (control, original code) | PASS: fair 1949209071948685202240 wei DAI, paid 996995029979775550; pair1 gains 1 WETH |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `dust out`; trader keeps 1 WETH, pair1 holds 100 WETH; the same swap sent directly pays 1949209071948685202240 wei DAI, equal to the quote |
| `test_patched_multihopMatchesQuoteAndSingleHopUnchanged` (functionality) | PASS: a single-hop swap pays the x*y=k amount as before; the 3-token swap equals `quote()` and the reference `FixedRouter` on identical pools, with no DAI or DOGE left in the router |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed router. "Go to the fix" stops on hop 2's quote, now computed from the
1974.316 DOGE hop 1 delivered.

## How to reproduce

```bash
cd 45354-h-01-berabotrouter-calculation-for-paths-longer-than-two-is_exp
forge test -vv
```

`test_multihop_pays_dust_and_keeps_weth` logs the fair and actual DAI amounts. `test_control_chained_amount_in_pays_fair_dai` asserts they match once the input is chained. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45354-h-01-berabotrouter-calculation-for-paths-longer-than-two-is.md
- Shieldify report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Berabot-Security-Review.md
- Portfolio entry: Shieldify audits portfolio, Berabot, January 2025, DEX aggregator

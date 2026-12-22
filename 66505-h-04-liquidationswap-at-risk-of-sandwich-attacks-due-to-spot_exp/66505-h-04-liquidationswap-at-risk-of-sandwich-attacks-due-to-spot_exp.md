# Regnum Aurum: LiquidationSwap's slippage floor is the already-sandwiched spot

> **Vulnerability classes:** `vuln/defi/sandwich-attack`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66505-h-04-liquidationswap-at-risk-of-sandwich-attacks-due-to-spot.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Stability pool receives 250 crvUSD instead of 500. Attacker nets 600 index tokens |
| **Vulnerable contract** | `LiquidationSwap._swap` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Local synthetic · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | min-out is a haircut of get_dy inside the same transaction |

## TL;DR

`_swap` reads `liquidityPool.get_dy` and sets `minDy` to that quote times `(10000 - slippageProtectionBps) / 10000`. The quote is the spot at execution time. A searcher sells index tokens first, so the spot the liquidation sees is already the bad price. With a 1% bps setting the check still passes. A 1000 index sale that was worth 500 crvUSD returns 250. The searcher buys the index back and finishes 600 index tokens ahead. The same sale with a floor taken from the pre-trade 500 reverts and the index stays unsold.

## The vulnerable code

```solidity
uint256 expectedDy = liquidityPool.get_dy(1, 0, amount);
if (expectedDy == 0) revert InvalidExchange();
uint256 minDy = enableSlippageProtection ? (expectedDy * (10000 - slippageProtectionBps)) / 10000 : 0; // @> VULN
liquidityPool.exchange(1, 0, amount, minDy);
```

## Root cause

Slippage protection compares the swap to itself. `get_dy` and `exchange` see the same manipulated reserves, so a haircut of the spot cannot detect a sandwich that already landed.

## Preconditions

- Slippage protection is on. Here `slippageProtectionBps` is 100.
- The pool is a constant-product index/crvUSD pool the liquidation sells into. Reserves start at 2000 index and 1500 crvUSD.
- The liquidation sells a large clip. This run sells 1000 index, the whole seized balance.

## Attack walkthrough

1. Fair `get_dy(1, 0, 1000)` on the opening reserves is 500 crvUSD.
2. The attacker sells 1000 index and receives 500 crvUSD. Reserves become 3000 index and 1000 crvUSD.
3. `liquidate` calls `_swap`. `get_dy` is now 250. `minDy` is 247.5. The swap returns 250 and passes the check.
4. The attacker sells the 500 crvUSD back and receives 1600 index. They started the call with 1000 index, so the profit is 600 index tokens.
5. The stability pool is short 250 crvUSD versus the fair quote.

## Diagrams

```mermaid
flowchart TD
    A["Fair sale of 1000 index returns 500 crvUSD"] --> B["Attacker sells index and moves the spot"]
    B --> C["Liquidation reads get_dy and sets minDy to 99 percent of that quote"]
    C --> D["Swap returns 250 crvUSD and the check passes"]
    D --> E["Attacker buys the index back and keeps 600 index"]
```

## Impact

The stability pool is the loser on the liquidation swap. In this constant-product example it receives half of the pre-trade output, and the searcher extracts 600 index tokens. The report's concern is the same shape on a large RAAC-NFT liquidation, where `swapPercentage` is typically most of the seized index balance.

## Fix

**Take the liquidation's slippage floor from a pre-transaction price, not from get_dy.** `_swap`
now values the clip at the pool's `price_oracle()`, the spot as it stood when the block began,
and applies `slippageProtectionBps` to that value. The PoC's constant-product pool gains that
Curve-style `price_oracle()` (three state variables appended after `reserve1`); `LiquidationSwap`'s
storage, its external functions and the `Exploit` are unchanged. This follows the shape of the fix
RAAC shipped ([`LiquidationSwap.sol`](https://github.com/GuardianOrg/RAAC-Core-Contracts-Bounty-Contest/blob/main/contracts/core/pools/StabilityPool/LiquidationSwap.sol)):
`expectedDy` no longer comes from `get_dy`.

```diff
     SwapToken public token1; // index
     uint256 public reserve0;
     uint256 public reserve1;
+    uint256 public lastPrice; // FIX: token0 per token1 (1e18) after the latest trade
+    uint256 public oraclePrice; // FIX: lastPrice as it stood when the current block began
+    uint256 public oracleBlock; // FIX: block in which oraclePrice was last rolled forward
 
     constructor(SwapToken _token0, SwapToken _token1) {
         token0 = _token0;
     function sync() external {
         reserve0 = token0.balanceOf(address(this));
         reserve1 = token1.balanceOf(address(this));
+        _rollOracle();
+        lastPrice = reserve0 * 1e18 / reserve1;
+        if (oraclePrice == 0) oraclePrice = lastPrice; // FIX: the first sync seeds the oracle
     }
 
+    /// @notice Like Curve's price_oracle(): token0 per token1 as of the start of this block.
+    /// Trades inside the current block (and so inside the current transaction) do not move it.
+    function price_oracle() public view returns (uint256) {
+        return block.number > oracleBlock ? lastPrice : oraclePrice;
+    }
+
+    function _rollOracle() internal {
+        if (block.number > oracleBlock) {
+            oraclePrice = lastPrice;
+            oracleBlock = block.number;
+        }
+    }
+
     function get_dy(uint256 i, uint256 j, uint256 dx) public view returns (uint256) {
         uint256 x = i == 0 ? reserve0 : reserve1;
         uint256 y = j == 0 ? reserve0 : reserve1;
     }
 
     function exchange(uint256 i, uint256 j, uint256 dx, uint256 minDy) external returns (uint256 dy) {
+        _rollOracle();
         dy = get_dy(i, j, dx);
         require(dy >= minDy, "slippage");
         SwapToken tin = i == 0 ? token0 : token1;
         if (j == 0) reserve0 -= dy;
         else reserve1 -= dy;
         require(tout.transfer(msg.sender, dy), "push");
+        lastPrice = reserve0 * 1e18 / reserve1;
     }
 }
 
     }
 
     function _swap(address sender, uint256 amount) internal {
-        uint256 expectedDy = liquidityPool.get_dy(1, 0, amount);
+        uint256 expectedDy = liquidityPool.price_oracle() * amount / 1e18; // FIX: value the clip at the pre-transaction price, not the in-transaction get_dy
         if (expectedDy == 0) revert InvalidExchange();
-        uint256 minDy = enableSlippageProtection ? (expectedDy * (10000 - slippageProtectionBps)) / 10000 : 0; // @> VULN: haircut of the spot quote, which the sandwich already moved
-        // FIX: apply slippageProtectionBps to a price fixed before this transaction (TWAP / keeper min)
+        uint256 minDy = enableSlippageProtection ? (expectedDy * (10000 - slippageProtectionBps)) / 10000 : 0; // haircut of a quote the sandwich cannot move
+        // FIX: slippageProtectionBps now applies to the block-start price_oracle() value above
```

**Why it stops the exploit.** The sandwich works because the floor is read from the same reserves
the front-run just moved. With the fix the front-run still drops the live quote for 1000 index from
500 to 250 crvUSD, but `price_oracle()` stays at 0.75 crvUSD per index for the rest of the block, so
`expectedDy` is 750 and `minDy` is 742.5. The pool's real output of 250 fails `require(dy >= minDy,
"slippage")`, and the revert unwinds the liquidation and the attacker's own front-run: the stability
pool keeps its 1000 index and the attacker ends with the 1000 index it started with, not 1600.
At the PoC's 1% setting the honest, unsandwiched sale of the same 1000 index (500 crvUSD) is also
below the 742.5 floor, so this exact clip reverts with or without the sandwich. With
`slippageProtectionBps` at 40% (set in `test_patched_floorPassesHonestClipButRejectsSandwich`) the
floor is 450: the honest sale clears at 500 and the sandwiched one (250) still reverts.

**Provenance.** Pashov's review marked H-04 Resolved and recommended applying the slippage
percentage to a weighted-average price instead of the spot. RAAC's later `LiquidationSwap` computes
`expectedDy = pricePerShare() * amount / crvUSD-USD price` from the RWA vault and a crvUSD oracle and
no longer calls `get_dy`; Pashov's 2025-08-12 review of the same repository (L-01) also notes that
`minDy` is now derived from `pricePerShare()`. The synthetic PoC has no vault or crvUSD oracle, and
`LiquidationSwap` cannot be given one without changing the `Exploit` that deploys it, so the patch
keeps the shipped shape (a linear valuation from a price the swap cannot move) and takes the price
from a block-start `price_oracle()` on the PoC's pool, in the spirit of the audit's weighted-price
recommendation. Like the shipped fix, the floor ignores price impact: an honest sale that is large
against the pool (here the whole 1000 index, 500 crvUSD at a 0.75 oracle price) also falls below a
1% floor, so such clips need a wider `slippageProtectionBps` or smaller swaps. The PoC's
`LiquidationSwap` has no setter for `slippageProtectionBps`, so the patch test sets it with
`vm.store` (slot 2 per `forge inspect`).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66505-h-04-liquidationswap-at-risk-of-sandwich-attacks-due-to-spot.sol](patch/src/test/66505-h-04-liquidationswap-at-risk-of-sandwich-attacks-due-to-spot.sol);
[test/66505-h-04-liquidationswap-at-risk-of-sandwich-attacks-due-to-spot_patch.sol](test/66505-h-04-liquidationswap-at-risk-of-sandwich-attacks-due-to-spot_patch.sol)
runs the same `Exploit` against it.

```bash
cd 66505-h-04-liquidationswap-at-risk-of-sandwich-attacks-due-to-spot_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_sandwich_extracts_600_index` (control, original code) | PASS: stability pool receives 250 crvUSD, attacker holds 1600 index (+600) |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `slippage`; `LiquidationSwap` keeps 1000 index, attacker keeps 1000 index and 0 crvUSD, pool reserves 1500 / 2000 |
| `test_patched_floorPassesHonestClipButRejectsSandwich` (functionality) | PASS: with `slippageProtectionBps` at 40% (floor 450), an honest liquidation of the full 1000 index sells for 500 crvUSD; the same attack on a fresh deployment still reverts with `slippage`, `LiquidationSwap` keeps 1000 index, attacker keeps 1000 index and 0 crvUSD |
| `test_patched_honestLiquidationStillSells` (functionality) | PASS: a 10 index liquidation sells at the live quote, above the 7.425 crvUSD floor |
| `test_patched_oracleFollowsPriceAcrossBlocks` (functionality) | PASS: a same-block trade leaves the oracle at 0.75; from the next block it reads the new spot and a liquidation clears there |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `expectedDy` line, which now reads
0.75 from `price_oracle()` instead of the moved `get_dy`.

## How to reproduce

```bash
cd 66505-h-04-liquidationswap-at-risk-of-sandwich-attacks-due-to-spot_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66505-h-04-liquidationswap-at-risk-of-sandwich-attacks-due-to-spot.md
- Report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-06-26.md
- Blamed lines: `LiquidationSwap._swap` `get_dy` haircut and `exchange(..., minDy)`, as quoted in that review

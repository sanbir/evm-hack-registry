# Lo0p — a Uniswap v4 lending hook prices collateral at the instant spot, so a one-block-old price pump drains it

> **Vulnerability classes:** vuln/oracle/spot-price-manipulation · vuln/defi/lending-collateral-manipulation · vuln/logic/fee-bypass
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Ethereum at block 26,637,448 and `[PASS] testExploit` plus `[PASS] testControl_RoundTripNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **~96.26 ETH gross** drained from the lo0p LOOP/ETH pool; the attacker nets **~19.19 ETH** on-chain (~$26.5K) after repaying the buy-in loan. The offline reconstruction nets **22.209837269085236411 ETH** (it skips the interleaved on-chain swaps and the builder tip, so it extracts a little more). |
| **Vulnerable contract** | lo0p LendingHookV2 [`0xB0cc755B03aBf0b981Dd57A0FB12b8a54E08facc`](https://etherscan.io/address/0xb0cc755b03abf0b981dd57a0fb12b8a54e08facc#code), reached through the Uniswap v4 PoolManager [`0x000000000004444c5dC75cB358380D2e3dE08A90`](https://etherscan.io/address/0x000000000004444c5dc75cb358380d2e3de08a90) |
| **Victim** | the LOOP/ETH v4 pool and the ETH the hook lends out of its own single-sided liquidity bands |
| **Attack tx** | deploy+buy [`0xc2b82538…cfb305`](https://etherscan.io/tx/0xc2b82538d956e2b251c6678101a20bfd8d7cfb3fadfcd50632d4ff7103cfb305) (block 26,637,449); finale [`0x68712a8a…7dd2db`](https://etherscan.io/tx/0x68712a8af99bbefe16c6be049830d664b6a2ff2459b8b5c3073df3e1f57dd2db) (block 26,637,452) |
| **Chain / block / date** | Ethereum / fork block **26,637,448** (parent of the price-pump buy) / 2026-12-15 |

## TL;DR

lo0p is a lending AMM built as a Uniswap v4 hook. It seeds its LOOP/ETH pool with single-sided LOOP liquidity, lends ETH out of those bands against LOOP collateral, and skims a 1% swap fee. Three defects compose into a self-funded price-manipulation drain:

1. **`borrow()` values collateral at the instant spot.** It reads `getSlot0` and lends `LTV_BPS = 40%` of the collateral's value at that one price. The only manipulation guard is a *same-block* lockout — `if (block.number <= lastSwapBlock) revert SwapInSameBlock()` — and waiting a single block clears it, so an inflated spot set one block earlier is trusted in full.
2. **An exact-output sell pays no fee.** `afterSwap` returns early when `params.amountSpecified >= 0`, so an exact-**output** sell pulls ETH out of the pool fee-free and crashes the price for free.
3. **`liquidate()` only rate-limits itself against `lastLiquidationBlock`, not swaps.** A position crashed by a swap earlier in the same transaction can be self-liquidated immediately; the hook dumps the collateral into the pool the attacker just drained and recovers only a few ETH against a full-value debt.

The attacker holds ~73 ETH across blocks (on-chain an Aave v3 credit-delegation borrow that settled three blocks before the buy — not a flash loan), pumps the spot with a fee-free exact-output buy of 672,000 LOOP (~67% of supply), waits past the buy block, borrows ~62 ETH against 485,000 LOOP valued at the inflated spot, crashes the price with a fee-free exact-output sell, self-liquidates the now-underwater position in the same tx (the hook recovers only ~1 ETH against the ~62 ETH it lent), repays the loan in full and keeps the difference. Ownership is renounced and every entrypoint used is public and permissionless.

Reproduction: the fee-free exact-output sell alone pulls a full **33 ETH** out of the pool with zero fee, and the self-liquidation recovers only **~1.08 ETH** against the **~62.10 ETH** borrowed. A benign pump-and-dump round trip with no `borrow()`/`liquidate()` only pays fees and curvature and *loses* 0.72 ETH — so the lending drain is the entire source of the gain.

## The call

```solidity
function borrow(uint256 collateralLOOP) external nonReentrant returns (uint256 boundBand, uint256 debtETH) {
    if (!poolInitialized) revert PoolNotInitializedErr();
    if (block.number <= lastSwapBlock) revert SwapInSameBlock();          // @> only a same-block lockout
    if (collateralLOOP == 0) revert CollateralBelowMin();

    require(loop.transferFrom(msg.sender, address(this), collateralLOOP), "LoopPullFail");

    (uint160 sqrtP, int24 currentTick,,) = poolManager.getSlot0(_poolId()); // @> INSTANT spot price
    uint256 collateralValue = LDF.loopValueInEth(sqrtP, collateralLOOP);    // @> collateral valued at the pumped spot
    // ... debt = collateralValue * LTV_BPS / 10_000  (40%)
}
```

`lastSwapBlock` is stamped to `block.number` inside `afterSwap` on every swap. The guard rejects a borrow only in the *same* block as the last swap, so the attacker pumps the spot in block N, lets block N+1 arrive, and `borrow()` in a later block reads the still-inflated `getSlot0` price with no further check. There is no TWAP and no averaging — the loan is sized off a price the borrower set a moment earlier.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant PM as PoolManager
    participant H as LendingHookV2
    participant P as LOOP ETH pool
    A->>PM: exact output buy 672k LOOP fee free
    PM->>P: price pumped, lastSwapBlock set
    Note over A: wait past the buy block
    A->>H: borrow 485k LOOP
    H->>PM: getSlot0 instant spot
    H->>A: lend 62 ETH at the inflated value
    A->>PM: exact output sell 33 ETH fee free
    PM->>P: price crashed
    A->>H: liquidate self same tx
    H->>P: dump collateral, recover 1 ETH
    A->>A: repay loan, keep the difference
```

## Fix

**Value `borrow()` collateral at a rate-limited reference price, not the instant spot.** The hook now keeps a reference tick that follows the pool tick by at most 10 ticks (about 0.1% of price) per block. It is advanced in `beforeSwap`, with the tick that was in force before the swap, and in `borrow()`, and collateral is valued at the lower of the spot and that reference. `quoteBorrow()` gets the same change so that the quote matches the loan. Nothing else changes: the two new variables are appended after the last existing one, the three immutables and every existing function signature stay as they are, and swaps, fees, `repay()` and `liquidate()` are untouched.

```diff
     function beforeSwap(address sender, PoolKey calldata key, SwapParams calldata params, bytes calldata)
 ...
         if (block.number == lastLiquidationBlock) {
             revert SwapBlockedByLiquidation();
         }
+        // Fix: advance the collateral reference with the tick in force BEFORE this swap.
+        (, int24 preSwapTick,,) = poolManager.getSlot0(_poolId());
+        _syncRefTick(preSwapTick);
         // Only handle BUY direction here (ETH-in). SELL handled in afterSwap.
 ...
     function borrow(uint256 collateralLOOP)
 ...
         (uint160 sqrtP, int24 currentTick,,) = poolManager.getSlot0(_poolId());
+        // Fix: value collateral at the lagging reference when it is below the spot.
+        uint160 valSqrtP = _collateralSqrtPrice(sqrtP, currentTick, _syncRefTick(currentTick));
 
         // Value collateral & size debt
-        uint256 collateralValue = LDF.loopValueInEth(sqrtP, collateralLOOP);
+        uint256 collateralValue = LDF.loopValueInEth(valSqrtP, collateralLOOP);
         if (collateralValue < MIN_COLLATERAL_VALUE) revert CollateralBelowMin();
 
         // Liquidation price -> band
-        uint256 spotEth = LDF.ethAtSqrtPrice(sqrtP);
+        uint256 spotEth = LDF.ethAtSqrtPrice(valSqrtP);
 ...
+    // ─── Collateral reference price (fix) ───────────────────────────────────
+    /// @notice Lagging reference tick for valuing collateral: it follows the pool tick by
+    ///         at most MAX_REF_TICK_MOVE_PER_BLOCK ticks per block. Appended after `_locked`.
+    int24  public refTick;
+    uint64 public refBlock;
+    int24  public constant MAX_REF_TICK_MOVE_PER_BLOCK = 10; // ~0.1 % of price per block
+
+    /// @dev Reference as of this block, given the pool tick in force since the last swap.
+    ///      The first use starts the reference at that tick.
+    function _refTickAt(int24 inForceTick) internal view returns (int24 ref) {
+        if (refBlock == 0) return inForceTick;
+        ref = refTick;
+        int256 maxMove = int256(block.number - refBlock) * MAX_REF_TICK_MOVE_PER_BLOCK;
+        int256 gap = int256(inForceTick) - ref;
+        if (gap > maxMove) ref = int24(ref + maxMove);
+        else if (gap < -maxMove) ref = int24(ref - maxMove);
+        else ref = inForceTick;
+    }
+
+    /// @dev Store the advanced reference: before every public swap (with the pre-swap tick)
+    ///      and in `borrow`, so the per-block budget is only spent on a price that was in force.
+    function _syncRefTick(int24 inForceTick) internal returns (int24 ref) {
+        ref = _refTickAt(inForceTick);
+        refTick = ref;
+        refBlock = uint64(block.number);
+    }
+
+    /// @dev sqrt price for valuing LOOP collateral: the spot, unless the reference prices
+    ///      LOOP lower (currency1 is LOOP, so a higher tick is a lower LOOP price).
+    function _collateralSqrtPrice(uint160 sqrtP, int24 currentTick, int24 ref) internal pure returns (uint160) {
+        return ref > currentTick ? TickMath.getSqrtPriceAtTick(ref) : sqrtP;
+    }
```

**Why it stops the exploit.** The drain needs `borrow()` to lend against the spot the attacker pumped four blocks earlier. In the patched run the pump itself is unchanged: the fee-free buy of 672,000 LOOP costs 72.11 ETH and lifts the value of 485,000 LOOP from 24.22 ETH to 155.24 ETH at the spot. But `beforeSwap` recorded the pre-pump tick as the reference, and four blocks let it move only 40 ticks (0.4%). `borrow()` therefore values the collateral at 24.32 ETH and offers 9.73 ETH, where the original code offers 62.10 ETH. That loan is covered by the collateral even at the pre-pump price, so the crash sell no longer leaves the position underwater: the exploit's `require(isUnderwater(...), "not underwater")` fails and `finish()` reverts. Nothing is lent, the pool keeps the 72.11 ETH the attacker paid in, the attacker is left with 672,000 LOOP, 0.89 ETH of unspent capital and a 73 ETH Aave loan it cannot repay.

The reference is rate-limited, not frozen. The pumped tick is about 18,580 ticks away from the pre-pump tick (a 6.4x price move), so the reference would need about 1,860 blocks, over six hours, of the pump being held in place to reach it, and during that time every LOOP holder can sell into the inflated price. The fee-free exact-output swaps and the same-transaction self-liquidation are separate defects that this patch leaves alone; it only stops them from being financed by an oversized loan.

**Provenance.** No post-mortem, fix commit or patched redeploy from the lo0p team was found; the incident coverage ([ChainCatcher via RootData](https://www.rootdata.com/news/870126), [PANews via Phemex](https://phemex.com/news/article/lending-amm-lo0p-loses-124k-in-oracle-manipulation-attack-106787)) names the cause, LOOP bought to inflate the spot and then used as collateral, but no fix. The patch is ours and removes that cause. It is not a windowed TWAP: Uniswap v4 pools have no built-in oracle and the deployed hook kept no price history, so an average would have nothing to work from when the fix goes live. A reference that may move at most 10 ticks per block needs one storage slot and no history. Its first use starts it at the tick then in force; a real upgrade should seed it at deployment and not leave that to the first swap or borrow.

**Verified with Foundry.** The patched source ([patch/src/src/LendingHookV2.sol](patch/src/src/LendingHookV2.sol)) is compiled with the on-chain hook's exact settings (solc 0.8.26, via-IR, optimizer 200 runs, evm `cancun`; the original source reproduces the deployed bytecode) and etched over the live hook at the fork block ([patch/runtime/](patch/runtime/0xb0cc755b03abf0b981dd57a0fb12b8a54e08facc.hex)), with the hook's storage kept. [test/Lo0p_patch.sol](test/Lo0p_patch.sol) runs the Playground exploit ([test/2026-12-Lo0p.sol](test/2026-12-Lo0p.sol)) against both versions:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-Lo0p_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPool` (control, original code) | PASS: the hook offers 62.097269418683804914 ETH against collateral worth 24.222676133768180054 ETH before the pump; attacker nets 22.209260247537183239 ETH after repaying the Aave loan |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the hook offers 9.728001311533546649 ETH; `finish()` reverts with `not underwater`; no new debt and no collateral taken; the pool manager holds 72.107822192321097706 ETH more than before; the Aave loan is still owed; only 0.892177807678902294 ETH of unspent capital is left to sweep |
| `test_patched_pumpedSpotDoesNotSizeLoan` (the mechanism, without the exploit's own `require`) | PASS: after the same pump and wait, a direct `borrow(485,000 LOOP)` lends 9.728001311533546648 ETH, 40% of the pre-pump value plus 0.4%, against 155.243173546709512285 ETH of collateral value at the pumped spot |
| `test_patched_honestBorrowAndRepayStillWork` (functionality) | PASS: a user buys 1 ETH of LOOP, and once the reference has caught up borrows 0.401812599539706526 ETH, 40% of the collateral's 1.004531498849266318 ETH spot value; `quoteBorrow()` agrees; a full repay returns all the collateral |

The folder's original tests (`testExploit`, `testControl_RoundTripNoProfit`) run on the unpatched hook and still pass.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed hook. "Go to the fix" jumps to the line in `borrow()` where the collateral is valued at the reference price, and "Watch the exploit fail" walks from the pump to the `not underwater` revert.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-Lo0p_exp -vv
```

`testExploit` asserts the exact-output sell was fee-free (`ethFromSellExactOut == 33 ether`), that the self-liquidation recovered far less than it lent (`liqProceeds < ethFromBorrow / 5`), that the Aave loan was repaid in full, and that the attacker ends net positive (measured 22.209837269085236411 ETH after repaying the loan). `testControl_RoundTripNoProfit` runs the same fee-free buy-and-sell round trip *without* `borrow()`/`liquidate()` and asserts it loses money, isolating the lending drain as the sole source of profit.

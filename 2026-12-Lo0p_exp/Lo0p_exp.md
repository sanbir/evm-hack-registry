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

**Value `borrow()` collateral at a manipulation-resistant price, not the instant `getSlot0` spot.** The same-block lockout is the wrong guard: it stops only atomic manipulation, while the attack moves the price one block early and borrows against it a block later. Size the loan off a time-weighted average price (a short TWAP the hook maintains from pool observations), so a single pumped block cannot inflate the collateral value.

```diff
 function borrow(uint256 collateralLOOP) external nonReentrant returns (uint256 boundBand, uint256 debtETH) {
     if (!poolInitialized) revert PoolNotInitializedErr();
     if (block.number <= lastSwapBlock) revert SwapInSameBlock();
     if (collateralLOOP == 0) revert CollateralBelowMin();

     require(loop.transferFrom(msg.sender, address(this), collateralLOOP), "LoopPullFail");

-    (uint160 sqrtP, int24 currentTick,,) = poolManager.getSlot0(_poolId());
+    // Price collateral off a time-weighted average so a one-block-old pump cannot inflate it.
+    // A flash pump that an arbitrageur has not yet reverted barely moves a 30-minute TWAP.
+    (uint160 sqrtP, int24 currentTick) = _twapSqrtPrice(_poolId(), TWAP_WINDOW);
     uint256 collateralValue = LDF.loopValueInEth(sqrtP, collateralLOOP);
```

**Why it stops the exploit.** The drain needs `borrow()` to lend against the pumped spot. With the collateral valued at a TWAP, the attacker's one-block-old pump barely moves the averaged price, so the hook lends roughly the collateral's true worth. The fee-free sell still crashes the spot, but the loan was never oversized, so after the self-liquidation and the loan repayment the round trip nets a loss — exactly like the negative-control test. The intended behaviour (borrow against honest collateral value) is preserved.

Two companion hardenings close the other two legs as defense-in-depth: charge the 1% fee on exact-**output** sells too (`afterSwap`/`beforeSwap` must not early-return on `amountSpecified >= 0`), and extend `liquidate()`'s guard to also reject when `block.number <= lastSwapBlock`, so a position cannot be crashed and self-liquidated in one transaction. Any one of the three fixes turns the attack unprofitable; fixing the collateral oracle is the root cause.

> **Provenance.** The LendingHookV2 source is verified on Etherscan. The incident spanned the deploy+buy tx `0xc2b82538…` and the finale tx `0x68712a8a…`; the Solidity above is the recommended patch, not a redeploy the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-Lo0p_exp -vv
```

`testExploit` asserts the exact-output sell was fee-free (`ethFromSellExactOut == 33 ether`), that the self-liquidation recovered far less than it lent (`liqProceeds < ethFromBorrow / 5`), that the Aave loan was repaid in full, and that the attacker ends net positive (measured 22.209837269085236411 ETH after repaying the loan). `testControl_RoundTripNoProfit` runs the same fee-free buy-and-sell round trip *without* `borrow()`/`liquidate()` and asserts it loses money, isolating the lending drain as the sole source of profit.

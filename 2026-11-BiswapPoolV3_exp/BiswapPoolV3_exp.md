# BiswapPoolV3 — zero-rounding burns leave phantom active liquidity

> On 24 November 2026 a Biswap V3 WBNB/BUSD pool on BNB Chain paid out its WBNB against liquidity that ten undersized burns had already removed from the position but never removed from `state.liquidity`.
>
> **Vulnerability classes:** vuln/defi/liquidity-accounting · vuln/arithmetic/rounding

---

## TL;DR

`burn` always deletes the liquidity from the position. It only subtracts that liquidity from the pool's active liquidity when the current-point withdrawal is non-zero. A position minted on the current point can be burned in slices small enough that both withdrawal amounts round to zero. After ten such slices the position is empty and `state.liquidity` is unchanged. The next swap treats that leftover figure as real liquidity and sells the pool's WBNB for dust.

The reproduction borrows 11,283 WBNB, sells it into the pool, mints 4,847,000,000 liquidity over `[-400050, -400000]`, burns it in ten slices of 484,700,000, and buys the WBNB back. The seedless Playground keeps **50159.241217964610283528 BUSD**. The Foundry suite logs 10,000 wei more because its unspent BUSD seed is still in the balance.

---

## Key information

| | |
|---|---|
| **Chain / block / date** | BNB Chain, block 135526419 (one block before the transaction), 2026-11-24 |
| **Victim** | BiswapPoolV3 WBNB/BUSD `0xc83F96f87f586A858a14C89e16434460BAc0B643` |
| **Loss** | ~$51K (SlowMist). Seedless reproduction: 50159.241217964610283528 BUSD. Suite log, including a 10,000 wei unspent seed: 50159.241217964610293528 BUSD. |
| **Bug class** | Active liquidity is not reduced when a burn's current-point amounts both round to zero |
| **Attack tx** | https://bscscan.com/tx/0x13b8310513cc7ff91ad24a966f6ced99aa535d2aef8a231e38737401c8e7f78c |
| **Fix** | Decrement `state.liquidity` for every burn of in-range liquidity, including when the token amounts round to zero |

---

## What happened

The pool was a Biswap V3 (iZiSwap-style) WBNB/BUSD pool. WBNB is token X and BUSD is token Y. At block 135526419 the current point was 224000, active liquidity was 0, and the pool held about 0.337 WBNB and 51,075 BUSD.

The reproduction takes a real PancakeSwap V3 flash loan of 11,283 WBNB from the USDT/WBNB pool and, inside the callback:

1. `swapX2Y` sells that WBNB into the victim pool, down to point `-400001`. The pool pays out about 50,994 BUSD. That BUSD is what later pays for the mint, so no prior BUSD balance is required.
2. `mint` opens 4,847,000,000 liquidity on `[-400050, -400000]`, a range that contains the new current point. The deposit is about 500 wei of BUSD.
3. `burn` is called ten times for 484,700,000 each. Every slice withdraws zero tokens at the current point.
4. `state.liquidity` is still 4,847,000,000. `swapY2X`, bounded at point `-394508`, buys the WBNB back for about 63,000 wei of BUSD.
5. A small PancakeSwap V2 swap covers the flash fee. The loan is repaid. The BUSD left over is the gain.

A control burn of the whole 4,847,000,000 in one call withdraws a non-zero amount, so the active-liquidity update runs and `state.liquidity` returns to 0. The same swap then has nothing to sell against.

## Root cause

The pool's burn path, in the liquidity module the pool delegatecalls, always removes the burned amount from the position and from the per-point deltas. The active-liquidity write is guarded:

```solidity
if (withRet.yc > 0 || withRet.xc > 0) {
    state.liquidity = curLiquidity - liquidDelta;
}
```

`yc` and `xc` are the amounts owed at the current point. At point `-400001` the position's X liquidity is zero, and `withdrawnLiquidityY * sqrtPrice_96 / 2**96` floors to zero for a 484,700,000 slice. Both sides are zero, the branch is skipped, and the position record is already empty. The next swap still walks `state.liquidity` and pays real tokens for it.

The ten-slice loop in the reproduction is the input that hits that branch:

```solidity
for (uint256 i = 0; i < BURN_COUNT; i++) {
    POOL.burn(LEFT_PT, RIGHT_PT, BURN_SLICE);
}
```

`mint`, `burn` and `swap` are permissionless. No role and no whitelist is required.

## Why it matters

Liquidity providers in this pool lose the WBNB the swap pays out against liquidity the position no longer has. One flash-loaned round trip took about 50,159 BUSD of value out of a pool that started with about 51,075 BUSD. The same shape applies to any Biswap V3 pool whose current point can be moved onto a freshly minted position and whose burn slice can be sized so both current-point amounts round to zero.

## How it was fixed

Subtract the burned liquidity from `state.liquidity` whenever the position is in range, before checking whether the withdrawal amounts are non-zero. A zero token amount is a rounding result, not a signal that the liquidity is still active. A single burn of the full position is not a fix: the caller chooses the slice size.

```mermaid
sequenceDiagram
    participant Attacker
    participant Flash as PancakeV3 USDT/WBNB
    participant Pool as Biswap WBNB/BUSD

    Attacker->>Flash: flash 11283 WBNB
    Attacker->>Pool: swapX2Y borrowed WBNB
    Note over Pool: current point moves to -400001
    Attacker->>Pool: mint 4847000000 liquidity
    loop 10 slices
        Attacker->>Pool: burn 484700000
        Note over Pool: amounts round to 0, active liquidity stays
    end
    Attacker->>Pool: swapY2X against the leftover liquidity
    Attacker->>Flash: repay the loan
    Attacker->>Attacker: keep the BUSD
```

## Fix

**Remove in-range burned liquidity from active liquidity even when the withdrawal rounds to zero.** `burn()` in the pool's `LiquidityModule` now updates `state.liquidity`, `liquidityX`, `feeTimesL` and `fee` whenever the burned range contains the current point, instead of only when the current-point amounts `yc` / `xc` are non-zero. It is a one-line change to the guard: the storage layout, the interface and the rest of `burn()` stay as they were.

```diff
         // update state
         Liquidity.Data storage lq = liquidity.get(msg.sender, leftPt, rightPt);
 
-        if (withRet.yc > 0 || withRet.xc > 0) {
+        if (leftPt <= currentState.currentPoint && rightPt > currentState.currentPoint) {
             state.liquidity = curLiquidity - liquidDelta;
             state.liquidityX = withRet.liquidityX;
             state.feeTimesL -= liquidDelta * lq.feeVote;
```

The new test is the same range test `_computeWithdrawXY` uses to compute `yc`, `xc` and `liquidityX`, and the same one under which `mint()` adds the liquidity. `mint()` rounds its current-point deposit up, so an in-range mint always adds to `state.liquidity`. An in-range burn now always subtracts, whatever the token amounts round to.

**Why it stops the exploit.** Each of the ten 484,700,000 slices still withdraws 0 tokens at point `-400001`. But the range `[-400050, -400000)` contains that point, so every slice lowers `state.liquidity`, and after the tenth it is back to 0. The exploit's check that the 4,847,000,000 is still there fails with `"phantom"`, and the flash loan, the dump and the mint all unwind. The pool keeps its 51,075.48 BUSD and 0.337 WBNB. Without that check, the same sequence (dump, mint, ten slices) is left with no liquidity below `-394508`. The swap back would buy 0 WBNB, and the pool reverts it with `"PR"`. The 11,283 WBNB from the dump stays in the pool.

**Provenance.** SlowMist's alert ([X post](https://x.com/SlowMist_Team/status/2125415036600606938), summarised by [Coinfomania](https://coinfomania.com/biswappoolv3-suffers-51k-loss-due-to-liquidity-flaw/) and [Cryip](https://cryip.co/?p=22501)) gives the cause: `burn()` skips the active-liquidity update when both current-point amounts round to zero. No Biswap statement, fix commit or patched redeploy was found. The upstream iZiSwap core (`izumiFinance/iZiSwap-core`, `contracts/liquidity.sol`) still has the same `withRet.yc > 0 || withRet.xc > 0` guard. The code change is therefore ours. It applies the fix described under "How it was fixed" above, which is a recommendation, not something the protocol is known to have shipped.

**Verified with Foundry.** The patched source ([patch/src/contracts/core/liquidity.sol](patch/src/contracts/core/liquidity.sol)) compiles with the on-chain module's exact settings (solc 0.8.16, optimizer 200 runs; the original source reproduces the deployed bytecode). It is etched over the `LiquidityModule` at `0xcbC5…44a1`, which the pool delegatecalls for `mint` / `burn` ([patch/runtime/](patch/runtime/0xcbc519bbd6e48061641ac2c332d050fc673e44a1.hex)). [test/BiswapPoolV3_patch.sol](test/BiswapPoolV3_patch.sol) runs the Playground exploit and the bare attack sequence against both versions at the PoC's fork block:

```bash
_shared/run_poc.sh 2026-11-BiswapPoolV3_exp --match-path test/BiswapPoolV3_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPool` (control, original code) | PASS: attacker gains 50,159.241217964610283528 BUSD; pool BUSD 51,075.48 → 81.50 |
| `test_vulnerable_phantomLiquidityBuysWbnbBackForDust` (control, original code) | PASS: `state.liquidity` stays 4,847,000,000 after ten burns; the swap back buys 11,282.61 WBNB for 63,257 wei of BUSD |
| `test_patched_exploitBlocked` (same exploit, patched code) | PASS: reverts with `"phantom"`; attacker gains 0; pool BUSD and WBNB unchanged |
| `test_patched_noPhantomLiquidityAfterZeroAmountBurns` (same sequence, no self-check) | PASS: `state.liquidity` is 0 after ten burns; the swap back reverts with `"PR"`; the pool keeps 11,283.29 WBNB |
| `test_patched_mintBurnCollectStillWork` (functionality) | PASS: an in-range mint and two partial burns move `state.liquidity` up and down by exactly the amounts; `collect` returns the deposit minus 2 wei WBNB and 4 wei BUSD of rounding; an out-of-range position never touches `state.liquidity` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed module. "Go to the fix" jumps to the first zero-amount burn, where `state.liquidity` is now lowered.

# SenseFinance — Curve read-only reentrancy stores a stale-low stETH price that the Sense wstETH adapter's scale reads

> **Vulnerability classes:** vuln/oracle/read-only-reentrancy · vuln/oracle/spot-price-as-oracle · vuln/defi/stored-stale-price
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Ethereum mainnet at block 26,731,345 (the parent of the attack block) and `[PASS] testExploit`.

---

## Key info

| | |
|---|---|
| **Loss** | **0.689178534350070845 wstETH** drained from the Sense wstETH adapter (~1.3K USD). The attacker nets **0.480511165746523676 wstETH + 0.011241938524500527 WETH** after funding a 0.25 WETH sponsor stake; the gains equal the on-chain transfers to the wei. |
| **Vulnerable contract** | Lido stETH safe price feed [`0xAb55Bf4DfBf469ebfe082b7872557D1F87692Fe6`](https://etherscan.io/address/0xab55bf4dfbf469ebfe082b7872557d1f87692fe6) (proxy) — `update_safe_price()` reads the Curve stETH/ETH pool's `get_dy` and stores it |
| **Victim** | Sense Finance wstETH adapter [`0x36c744Dd2916E9E04173Bee9d93D554f955a999d`](https://etherscan.io/address/0x36c744dd2916e9e04173bee9d93d554f955a999d) — its `scale` is `safe_price_value() * stEthPerToken` |
| **Attacker** | [`0x64c0d6c4868ae2da060ef9ef7a059fb878a1e68b`](https://etherscan.io/address/0x64c0d6c4868ae2da060ef9ef7a059fb878a1e68b) · attack contract [`0x16b48b96c0168523f8296a2320ccb6f8f6994ef0`](https://etherscan.io/address/0x16b48b96c0168523f8296a2320ccb6f8f6994ef0) |
| **Attack tx** | [`0x42209bb2e5ca0622f9540623331e500aff7886ebe67b0c467cc784eca0c7edb6`](https://etherscan.io/tx/0x42209bb2e5ca0622f9540623331e500aff7886ebe67b0c467cc784eca0c7edb6) (block 26,731,346, index 0) |
| **Chain / block / date** | Ethereum mainnet / fork block **26,731,345** (parent of the attack block) / 2026-12-28 |

## TL;DR

Sense Finance's wstETH adapter prices the underlying with `scale = safe_price_value() * stEthPerToken`. `safe_price_value()` is whatever was last written by a **permissionless** `update_safe_price()`, and that writer reads the stETH price from the Curve stETH/ETH pool's `get_dy`. `get_dy` is a **spot** read of the pool's balances, so it can be moved — and worse, it can be read **mid-update**: while Curve's `remove_liquidity` is sending ETH to the receiver, the pool has already debited its balances but not finished, so a price sampled from inside that ETH-receive callback is too low (0.9583 instead of ~0.999). This is the classic Curve read-only-reentrancy surface.

The attacker stores a **low** price, mints Sense PT/YT against wstETH at the **normal** scale, then stores the low price again and redeems (`combine`) the same PT/YT for **more** wstETH than were put in. One SparkLend flash loan of WETH + wstETH funds the Curve liquidity round trip that opens the reentrancy window; the adapter loses 0.6892 wstETH, and after repaying the flash loan and the 0.25 WETH sponsor stake the attacker keeps 0.4805 wstETH + 0.0112 WETH. Sense had a near-identical [2022 post-mortem](https://medium.com/sensefinance/post-mortem-stale-steth-price-feed-in-a7-c70d648bef89) for a stale stETH feed; this is the same root cause resurfacing through the Curve read-only-reentrancy variant.

## The call

The adapter's scale multiplies a **stored** safe price by Lido's `stEthPerToken`. The safe price is refreshed by anyone, from the Curve pool's spot `get_dy`:

```solidity
// Sense wstETH adapter — scale() (conceptually):
function scale() public returns (uint256) {
    uint256 p = FEED.safe_price_value();        // @> last value stored by ANYONE via update_safe_price()
    return p * WSTETH.stEthPerToken() / 1e18;
}

// Lido stETH safe price feed — update_safe_price() (permissionless writer):
function update_safe_price() external returns (uint256) {
    uint256 p = CURVE.get_dy(1, 0, 1e18);        // @> SPOT read of the stETH/ETH pool balances
    safe_price_value = p;                        // @> stored verbatim, no sanity band, no freshness guard
    return p;
}
```

`get_dy` reads the pool's **current** balances with no reentrancy guard against *view* calls. During `remove_liquidity` the pool sends ETH to the receiver before its balances settle, so a `receive()` hook that calls `update_safe_price()` at that instant stores a price distorted downward:

```solidity
// attacker receive(), reached during Curve remove_liquidity's ETH send:
receive() external payable {
    // the large ETH leg of remove_liquidity is the read-only-reentrancy window
    if (msg.sender == address(CURVE) && msg.value > 1000 ether) FEED.update_safe_price(); // @> stores the low price
}
```

Because `issue()` consumes wstETH at the honest scale but `combine()` returns wstETH at the distorted-low scale, the same PT/YT redeem for more underlying than they cost.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant S as SparkLend
    participant C as Curve stETH/ETH
    participant F as stETH safe feed
    participant D as Sense divider/adapter
    A->>S: flash loan WETH and wstETH
    A->>C: add_liquidity, then remove_liquidity
    C-->>A: ETH send (receive) — read-only reentrancy window
    A->>F: update_safe_price() stores LOW price
    A->>F: sponsor new series, update_safe_price() stores normal price
    A->>D: issue() PT/YT with wstETH at NORMAL scale
    A->>C: distort again -> store LOW price
    A->>D: combine() redeems same PT/YT for MORE wstETH (low scale)
    A->>S: repay flash loan — keep 0.4805 wstETH and 0.0112 WETH
```

## Fix

**Take the adapter's scale from Lido's own wstETH rate, not from the stored Curve price.** `WstETHAdapter.scale()` returns `getPooledEthByShares(1 ether)` and no longer multiplies it by the feed's `safe_price_value()`. Nothing else changes: same storage, same immutables, same interface. This is the `scale()` line of the fix Sense shipped for this adapter design in July 2022 ([commit c364da6](https://github.com/sense-finance/sense-v1/commit/c364da6683a223fda38d3e81da60816fb164230a)), for the stale stETH price feed problem described in its [post-mortem](https://medium.com/sensefinance/post-mortem-stale-steth-price-feed-in-a7-c70d648bef89). The adapter attacked here still ran the code from before that commit.

```diff
     /// @return exRate Eth per wstEtH (natively in 18 decimals)
     function scale() external virtual override returns (uint256 exRate) {
-        exRate = _wstEthToEthRate();
+        exRate = StETHLike(STETH).getPooledEthByShares(1 ether);
 
         if (exRate != scaleStored) {
             // update value only if different than the previous
```

**Why it stops the exploit.** The drain needs `combine()` to see a lower scale than `issue()` did. The scale was `safe_price_value() * getPooledEthByShares(1 ether)`, and the attacker moved the first factor from 0.9990 to 0.9583 between the two calls. With the fix the scale is 1.253211727983050187 at both calls, whatever is stored in the feed (the patched run still stores 0.9583 there twice). `combine()` returns 17.257569411985804345 wstETH for the 17.300821465649929168 issued, which is the deposit less the 0.25% issuance fee, instead of 17.99. The exploit ends 0.2519 wstETH short of its 146,293.05 wstETH flash loan, SparkLend's repayment `transferFrom` reverts with `ERC20: transfer amount exceeds balance`, and the adapter keeps its wstETH.

**Provenance.** Sense's own fix, adopted in part. Commit c364da6 ("remove ETH as underlying and replace it with stETH") removes the price feed from the wstETH adapter, and the lines it removes are the lines of the verified source of the adapter attacked here. The patched line is that commit's `scale()` line verbatim. The rest of the commit needs a redeploy and is not applied: it changes the adapter's underlying from WETH to stETH (an immutable), rewrites `wrapUnderlying` and `unwrapTarget` for stETH, prices the underlying with Chainlink, and sets the first cached scale in the constructor. The patched adapter therefore still names WETH as its underlying while its scale counts stETH per wstETH; at the fork block the two differ by under 0.1% (the stored price was 0.9993), and open series see that as a one-time scale increase. No post-mortem or fix for the December 2026 incident itself was found.

One correction to the feed code shown under "The call", which is a reconstruction: Lido's feed is verified ([implementation, Vyper](https://etherscan.io/address/0x310459750ce8f46b8615378e79dbd985ba77332b#code)), and `update_safe_price()` does not store the pool price unchecked. It reverts with `price is not safe` unless the pool price is within `max_safe_price_difference` of `stethPrice()`, the Merkle-proven price of Lido's state oracle. In this run that anchor was 0.9897 and the stored 0.9583 was 3.17% below it, inside the band. A reference band on the feed was in place and did not stop the attack, which is why the fix is in the adapter.

**Verified with Foundry.** The patched source ([patch/src/@sense-finance/v1-core/src/adapters/lido/WstETHAdapter.sol](patch/src/@sense-finance/v1-core/src/adapters/lido/WstETHAdapter.sol)) is compiled with the on-chain adapter's settings (solc 0.8.11; the original source reproduces the deployed bytecode, so the patched runtime differs only by the fix), the adapter's immutables are carried over, and the result ([patch/runtime/](patch/runtime/0x36c744dd2916e9e04173bee9d93d554f955a999d.hex)) is etched over the adapter at the fork block. [test/SenseFinance_patch.sol](test/SenseFinance_patch.sol) runs the Playground exploit ([test/2026-12-SenseFinance.sol](test/2026-12-SenseFinance.sol)) against both versions. Two more tests repeat the core of the attack without the flash loan, setting the feed's stored price with `vm.mockCall`.

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-SenseFinance_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_adapterDrained` (control, original code) | PASS: attacker gains 0.480511165746523676 wstETH and 0.011241938524500527 WETH; adapter loses 0.689178534350070845 wstETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ERC20: transfer amount exceeds balance`; attacker gains nothing; adapter wstETH unchanged |
| `test_vulnerable_priceDropInflatesCombine` (control, original code) | PASS: stored price 0.9583 when the series is sponsored and again before `combine()`; 10 wstETH issued come back as 10.401287964292254714 |
| `test_patched_priceDropDoesNotInflateCombine` (same sequence, patched code) | PASS: 10 wstETH come back as 9.974999999999999999, the deposit less the 0.025 wstETH fee; the adapter loses nothing |
| `test_patched_issueCombineRoundTrip` (functionality) | PASS: `scale()` equals Lido's rate, 1.253211727983050187; sponsor a series, issue 5 wstETH, combine returns 4.987499999999999999 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed adapter. "Go to the fix" lands on the `scale()` call inside `combine()`, which now returns the same rate `issue()` used.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-SenseFinance_exp -vv
```

`testExploit` flash-borrows WETH + wstETH from SparkLend, opens the Curve read-only-reentrancy window to store the low price, issues PT/YT at the honest scale and redeems them at the distorted scale, and asserts the attacker's gains equal the on-chain transfers to the wei: **0.480511165746523676 wstETH** and **0.011241938524500527 WETH**, with the adapter down **0.689178534350070845 wstETH**.

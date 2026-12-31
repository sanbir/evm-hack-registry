# SenseFinance — Curve read-only reentrancy stores a stale-low stETH price that the Sense wstETH adapter's scale reads

> **Vulnerability classes:** vuln/oracle/read-only-reentrancy · vuln/oracle/spot-price-as-oracle · vuln/defi/stored-stale-price
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Ethereum mainnet at block 26,731,345 (the parent of the attack block) and `[PASS] testExploit`.

---

## Key info

| | |
|---|---|
| **Loss** | **0.689178534350070845 wstETH** drained from the Sense wstETH adapter (~1.3K USD). The attacker nets **0.480511165746523676 wstETH + 0.011241938524500527 WETH** after funding a 0.25 WETH sponsor stake; the gains equal the on-chain transfers to the wei. |
| **Vulnerable contract** | Sense Finance wstETH adapter [`0x36c744Dd2916E9E04173Bee9d93D554f955a999d`](https://etherscan.io/address/0x36c744dd2916e9e04173bee9d93d554f955a999d) (`WstETHAdapter`) — its `scale()` is `safe_price_value() * getPooledEthByShares(1 ether)`. The first factor is the price last stored in Lido's stETH safe price feed [`0xAb55Bf4DfBf469ebfe082b7872557D1F87692Fe6`](https://etherscan.io/address/0xab55bf4dfbf469ebfe082b7872557d1f87692fe6) (proxy), whose permissionless `update_safe_price()` stores the Curve stETH/ETH pool's `get_dy` when it is within 5% of the feed's reference price |
| **Victim** | The same adapter — it holds the wstETH deposited into Sense's wstETH series, and `combine()` paid the extra wstETH out of that balance |
| **Attacker** | [`0x64c0d6c4868ae2da060ef9ef7a059fb878a1e68b`](https://etherscan.io/address/0x64c0d6c4868ae2da060ef9ef7a059fb878a1e68b) · attack contract [`0x16b48b96c0168523f8296a2320ccb6f8f6994ef0`](https://etherscan.io/address/0x16b48b96c0168523f8296a2320ccb6f8f6994ef0) |
| **Attack tx** | [`0x42209bb2e5ca0622f9540623331e500aff7886ebe67b0c467cc784eca0c7edb6`](https://etherscan.io/tx/0x42209bb2e5ca0622f9540623331e500aff7886ebe67b0c467cc784eca0c7edb6) (block 26,731,346, index 0) |
| **Chain / block / date** | Ethereum mainnet / fork block **26,731,345** (parent of the attack block) / 2026-12-28 |

## TL;DR

Sense Finance's wstETH adapter multiplied Lido's wstETH rate by a stETH/ETH price that anyone could refresh from the Curve stETH/ETH pool. An attacker stored a lowered price from inside a Curve withdrawal callback and redeemed Sense PT/YT for 0.6892 wstETH more than was deposited.

The adapter values wstETH with `scale = safe_price_value() * getPooledEthByShares(1 ether)`. `safe_price_value()` is the price last stored in Lido's stETH price feed by a **permissionless** `update_safe_price()`, and that writer reads the stETH price from the Curve stETH/ETH pool's `get_dy`. It stores the pool price only when it is within `max_safe_price_difference` (5% at the fork block) of `stethPrice()`, the Merkle-proven reference price of Lido's state oracle, and reverts with `price is not safe` otherwise. `get_dy` is a **spot** read of the pool's balances, so inside that band it can be moved — and worse, it can be read **mid-update**: while Curve's `remove_liquidity` is sending ETH to the receiver, the pool has paid out its ETH but still holds the stETH, so a price sampled from inside that ETH-receive callback is too low (0.9583 instead of ~0.999). That is 3.17% below the reference price of 0.9897, inside the band, so the feed stores it. This is the classic Curve read-only-reentrancy surface.

The attacker stores a **low** price and sponsors a new Sense series while it is in place, stores the normal price again and mints Sense PT/YT against wstETH at the **normal** scale, then stores the low price again and redeems (`combine`) the same PT/YT for **more** wstETH than were put in. One SparkLend flash loan of WETH + wstETH funds the Curve liquidity round trip that opens the reentrancy window; the adapter loses 0.6892 wstETH, and after repaying the flash loan and paying the 0.25 WETH sponsor stake the attacker keeps 0.4805 wstETH + 0.0112 WETH. Sense described a stale stETH price feed in a [2022 post-mortem](https://medium.com/sensefinance/post-mortem-stale-steth-price-feed-in-a7-c70d648bef89) and took the feed out of this adapter design's `scale()` in July 2022; the adapter attacked here still ran the earlier code, so the same dependency was used again, this time through Curve's read-only reentrancy.

## The call

The adapter's scale multiplies a **stored** safe price by Lido's wstETH rate, `getPooledEthByShares(1 ether)`. The safe price is refreshed by anyone, from the Curve pool's spot `get_dy`, as long as it stays within a band around a reference price:

```solidity
// Sense wstETH adapter (WstETHAdapter, verified source) — scale() and _wstEthToEthRate():
/// @return exRate Eth per wstEtH (natively in 18 decimals)
function scale() external virtual override returns (uint256 exRate) {
    exRate = _wstEthToEthRate();

    if (exRate != scaleStored) {
        // update value only if different than the previous
        scaleStored = exRate;
    }
}

// ...

function _wstEthToEthRate() internal view returns (uint256 exRate) {
    // In order to account for the stETH/ETH CurveStableSwap rate,
    // we use `safe_price_value` from Lido's stETH price feed.
    // https://docs.lido.fi/contracts/steth-price-feed#steth-price-feed-specification
    // @> last value stored by ANYONE via update_safe_price()
    uint256 stEthEth = StEthPriceFeedLike(STETHPRICEFEED).safe_price_value(); // returns the cached stETH/ETH safe price
    uint256 wstETHstETH = StETHLike(STETH).getPooledEthByShares(1 ether); // stETH tokens per one wstETH
    exRate = stEthEth.fmul(wstETHstETH);
}
```

The feed is a proxy in front of a Vyper implementation, [`0x310459750Ce8f46b8615378E79dbd985BA77332b`](https://etherscan.io/address/0x310459750ce8f46b8615378e79dbd985ba77332b#code) (verified):

```python
# Lido stETH safe price feed (implementation, verified source) —
# _current_price(), _update_safe_price() and update_safe_price() (permissionless writer):
@view
@internal
def _current_price() -> (uint256, bool, uint256):
    # @> SPOT read of the stETH/ETH pool balances
    pool_price: uint256 = StableSwap(self.curve_pool_address).get_dy(CURVE_STETH_INDEX, CURVE_ETH_INDEX, 10**18)
    oracle_price: uint256 = StableSwapStateOracle(self.stable_swap_oracle_address).stethPrice()
    # @> the sanity band: pool price against the state oracle's proven price
    has_changed_unsafely: bool = self._percentage_diff(pool_price, oracle_price) > self.max_safe_price_difference
    return (pool_price, has_changed_unsafely, oracle_price)

# ...

@internal
def _update_safe_price() -> uint256:
    price: uint256 = 0
    has_changed_unsafely: bool = True
    _: uint256 = 0
    price, has_changed_unsafely, _ = self._current_price()
    assert not has_changed_unsafely, "price is not safe"

    price = min(10**18, price)
    log SafePriceUpdated(self.safe_price_value, price)

    # @> any pool price inside the band is stored, whoever calls and whenever
    self.safe_price_value = price
    self.safe_price_timestamp = block.timestamp

    return price


@external
def update_safe_price() -> uint256:
    # ...
    return self._update_safe_price()
```

`get_dy` reads the pool's **current** balances with no reentrancy guard against *view* calls. During `remove_liquidity` the pool sends ETH to the receiver before it transfers the stETH, so a `receive()` hook that calls `update_safe_price()` at that instant stores a price distorted downward:

```solidity
// PoC attack contract (SenseAttacker) — receive(), reached during Curve remove_liquidity's ETH send:
receive() external payable {
    // the large ETH leg of remove_liquidity is the read-only-reentrancy window
    if (msg.sender == address(CURVE) && msg.value > 1000 ether) FEED.update_safe_price(); // @> stores the low price
}
```

The feed's band does not stop this. At the fork block `max_safe_price_difference` is 500 (5%) and `stethPrice()` is 0.9897, so the 0.9583 read inside the callback, 3.17% below it, is accepted. The adapter then uses the stored value as is: it reads `safe_price_value()` alone and does not look at the timestamp stored next to it.

Because `issue()` consumes wstETH at the honest scale but `combine()` returns wstETH at the distorted-low scale, the same PT/YT redeem for more wstETH than they cost. The low scale `combine()` pays at is the series' `maxscale`: the Divider records it when the series is sponsored and uses it whenever the adapter's current scale is not above it, which is why the attacker sponsors a new series at the low price and stores the low price again before `combine()`.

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
    A->>F: update_safe_price() stores LOW price, inside the feed band
    A->>D: sponsor new series at LOW scale
    A->>F: update_safe_price() stores normal price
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

Lido's feed is verified ([implementation, Vyper](https://etherscan.io/address/0x310459750ce8f46b8615378e79dbd985ba77332b#code)), and `update_safe_price()` does not store the pool price unchecked. It reverts with `price is not safe` unless the pool price is within `max_safe_price_difference` of `stethPrice()`, the Merkle-proven price of Lido's state oracle. In this run that anchor was 0.9897 and the stored 0.9583 was 3.17% below it, inside the band. A reference band on the feed was in place and did not stop the attack, which is why the fix is in the adapter.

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

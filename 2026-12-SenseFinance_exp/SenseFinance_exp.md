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

**Do not derive the stored safe price from a spot `get_dy`, and never let it be sampled mid-update.** Two independent defenses each stop this:

1. Price the underlying from a **manipulation-resistant** source — Lido's `stEthPerToken` / `getPooledEthByShares` (the protocol's own exchange rate) or a Chainlink stETH/ETH feed — instead of the Curve pool's instantaneous `get_dy`.
2. If a Curve-derived price is kept, guard the **read** against read-only reentrancy by calling the pool's reentrancy-lock check (e.g. `remove_liquidity(0, [0,0])` / `withdraw_admin_fees` lock, or Curve's `get_virtual_price` lock pattern) before trusting `get_dy`, so a value sampled during an in-flight `remove_liquidity` reverts.

```diff
 function update_safe_price() external returns (uint256) {
-    uint256 p = CURVE.get_dy(1, 0, 1e18);   // spot, and readable mid-remove_liquidity
+    // Revert if the Curve pool is mid-operation (read-only-reentrancy guard):
+    CURVE.claim_admin_fees();                // or any call that takes the pool's reentrancy lock
+    uint256 p = CURVE.get_dy(1, 0, 1e18);
+    uint256 ref = STETH.getPooledEthByShares(1e18);   // Lido's own rate, not movable in-tx
+    require(p <= ref * (1e4 + maxDevBps) / 1e4
+         && p >= ref * (1e4 - maxDevBps) / 1e4, "stETH price out of band");
     safe_price_value = p;
     return p;
 }
```

**Why it stops the exploit.** The drain needs `combine()` to see a lower scale than `issue()` did. With a reentrancy-locked read, the `update_safe_price()` call made from inside `remove_liquidity`'s ETH send reverts, so the low price is never stored; with a reference band, a price distorted ~4% below Lido's own rate is rejected. Either way `issue()` and `combine()` run at the same honest scale and the redeem returns no more than it cost.

> **Provenance.** The incident was surfaced on-chain; the safe-price-feed and adapter sources above are a reconstruction of the vulnerable read/store step and the recommended patch, not source the project is known to have shipped. The PoC calls the live `update_safe_price`, `issue`, and `combine` on the real mainnet contracts and reproduces the loss to the wei without relying on any reconstructed source.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-SenseFinance_exp -vv
```

`testExploit` flash-borrows WETH + wstETH from SparkLend, opens the Curve read-only-reentrancy window to store the low price, issues PT/YT at the honest scale and redeems them at the distorted scale, and asserts the attacker's gains equal the on-chain transfers to the wei: **0.480511165746523676 wstETH** and **0.011241938524500527 WETH**, with the adapter down **0.689178534350070845 wstETH**.

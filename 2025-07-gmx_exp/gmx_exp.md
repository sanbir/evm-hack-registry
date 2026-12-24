# GMX v1 Exploit — An ETH Payout Lets a Trader Open Shorts That GMX's Price Tracker Never Sees (~$41M)

> **Vulnerability classes:** vuln/reentrancy/cross-contract · vuln/logic/missing-state-update · vuln/logic/incorrect-accounting

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo
> contains many unrelated PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources under [sources/](sources/) — the bug is in how
> [OrderBook.sol](sources/OrderBook_09f77E/contracts_core_OrderBook.sol) pays out ETH, and the damage is in
> [ShortsTracker.sol](sources/ShortsTracker_f58eEc/contracts_core_ShortsTracker.sol) and [GlpManager.sol](sources/GlpManager_3963Ff/contracts_core_GlpManager.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~$41M** — GLP-pool reserves drained across 9 tokens (WETH, BTC/WBTC, USDC, USDe, LINK, UNI, USDT, FRAX, DAI) |
| **Vulnerable contracts** | GMX v1 **OrderBook** — [`0x09f77E8A13De9a35a7231028187e9fD5DB8a2ACB`](https://arbiscan.io/address/0x09f77E8A13De9a35a7231028187e9fD5DB8a2ACB#code) (the re-entrancy) · **ShortsTracker** `0xf58eEc83Ba28ddd79390B9e90C4d3EbfF1d434da` and **GlpManager** — [`0x3963FfC9dff443c2A94f21b129D429891E32ec18`](https://arbiscan.io/address/0x3963FfC9dff443c2A94f21b129D429891E32ec18#code) (the wrong price) |
| **Victim pool** | GMX v1 GLP pool (the Vault); GLP token `0x4277f8F2c384827B5273592FF7CeBd9f2C1ac258` |
| **Other contracts used** | Vault `0x489ee0…7C4A`, PositionManager `0x75E42e…4A0C`, PositionRouter `0xb87a43…09868`, FastPriceFeed `0x11D628…3BB7`, RewardRouterV2 `0xB95DB5…71F5` |
| **Attack tx (first leg)** | `0x0b8cd648fb585bc3d421fc02150013eab79e211ef8d1c68100f2820ce90a4712` (open ETH long); profit leg traced through the PoC |
| **Chain / block / date** | Arbitrum One / fork at **355,878,384** (block of attack 355,878,385) / **2025-07-09** (12:22 UTC) |
| **Compiler (Vault)** | Solidity **v0.6.12**, optimizer 1 run |
| **Bug class** | Re-entrancy across contracts: the trader gets control while direct trading on the Vault is switched on, and skips the contract that tracks the average short price |

> References: GMX's write-up, [GLP funds on Arbitrum fully recovered](https://gmxio.substack.com/p/glp-funds-on-arbitrum-fully-recovered), and its [first statement](https://x.com/GMX_IO/status/1943336664102756471) (~$42M). The DeFiHackLabs registry records **$41M**, which matches the ~$41.1M this PoC reproduces.

---

## TL;DR

GMX v1 sent ETH to a trader in the middle of closing their order. At that moment, direct trading on GMX's main vault was switched on. The attacker's contract used the ETH payment to run its own code and open large Bitcoin shorts directly on the vault. GMX's average short price was not updated for them, so its records went wrong, the price of its GLP token jumped, and the attacker cashed in GLP for about $41M.

1. GMX v1 allows new positions only while a switch, `isLeverageEnabled`, is on. Its own contracts turn it on for one
   order and then off again. Before that, they update the average short price in **ShortsTracker**.
2. The attacker closes half of an ETH long. While the switch is on ([output.txt:900](output.txt)), **OrderBook** sends
   them 0.0996 ETH with no gas limit, and their `fallback()` runs ([output.txt:1069](output.txt)).
3. From there they call `Vault.increasePosition` directly and open a $90,030 BTC short. **ShortsTracker isn't told.**
4. They close the short the normal way. ShortsTracker is told about the close only, and does its sum with a position it
   never saw being opened. Its average BTC short price falls from $108,758 to $104,920.
5. After five rounds the average is **$1,122**, while BTC trades at about $109,500 ([output.txt:16-22](output.txt)).
6. The attacker mints GLP, then opens a $15.4M short the same way. GMX now believes that its traders are losing
   **$1.49 billion** to the pool. GLP looks far more valuable, and the attacker redeems it for the pool's tokens.

---

## Background — what GMX v1 / GLP is

GMX v1 is a perpetual-DEX whose liquidity sits in a single **Vault** holding a basket of tokens (WETH, WBTC, USDC,
USDe, LINK, UNI, USDT, FRAX, DAI on Arbitrum). Liquidity providers mint **GLP** by depositing any whitelisted
token; GLP represents a pro-rata claim on the basket. The GLP price is:

```
glpPrice = AUM / glpTotalSupply
mintAmount   = depositUsd  × glpSupply / AUM
redeemAmount = glpAmount   × AUM       / glpSupply  (paid out in the chosen token)
```

`AUM` is computed by `GlpManager.getAum()`
([GlpManager.sol:136-179](sources/GlpManager_3963Ff/contracts_core_GlpManager.sol#L136-L179)). For each
non-stable token it adds pool value, `guaranteedUsd`, and crucially the **aggregate short PnL**:

```solidity
uint256 size = _vault.globalShortSizes(token);
if (size > 0) {
    (uint256 delta, bool hasProfit) = getGlobalShortDelta(token, price, size);
    if (!hasProfit) { aum = aum.add(delta); }      // shorts are losing → LPs gain
    else            { shortProfits = shortProfits.add(delta); }
}
```

Traders open shorts/longs via the **OrderBook** / **PositionRouter**; orders are settled by keepers
(`PositionManager.executeIncreaseOrder/executeDecreaseOrder`, `PositionRouter.executeDecreasePositions`),
which read prices from the **FastPriceFeed**. The PositionRouter also calls a function chosen by the trader,
`gmxPositionCallback`, after it settles an order. The attacker used that only to queue the next order.

Two contracts store an average short price. The Vault has its own, but GLP doesn't use it. `GlpManager` reads the one
in **ShortsTracker** (`isGlobalShortDataReady` is true, with full weight). ShortsTracker doesn't watch the Vault. It
knows only what GMX's order contracts tell it.

On-chain state at the fork block (from the trace, [output.txt](output.txt)):

| Item | Value |
|---|---|
| GLP totalSupply (start of profit leg) | 36,401,537 × 1e18 GLP |
| BTC `globalShortSizes` before the attack | 1.537e34 (≈ $15,373) |
| BTC `globalShortSizes` during the redemption | 1.540e37 (≈ $15.4M) |
| BTC average short price in ShortsTracker, before | **1.087e35** (≈ $108,757 / BTC × 1e30) |
| BTC average short price in ShortsTracker, after | **1.122e33** (≈ $1,122 / BTC × 1e30) |
| BTC `getMinPrice` (mark) | 1.095e35 (≈ $109,505) |
| Vault tokens whitelisted | 10 |

---

## The vulnerable code

### 1. The order contract opens a window

```solidity
// PositionManager.executeDecreaseOrder
// should be called strictly before position is updated in Vault
IShortsTracker(shortsTracker).updateGlobalShortData(_account, collateralToken, indexToken, isLong, sizeDelta, markPrice, false);

ITimelock(timelock).enableLeverage(_vault);                                    // ⚠️ window opens
IOrderBook(orderBook).executeDecreaseOrder(_account, _orderIndex, _feeReceiver);
ITimelock(timelock).disableLeverage(_vault);                                   // window closes
```
([PositionManager.executeDecreaseOrder](sources/PositionManager_75E42e/contracts_core_PositionManager.sol#L249-L273))

### 2. Inside the window, OrderBook gives the trader control (the bug)

```solidity
// OrderBook.executeDecreaseOrder
if (order.collateralToken == weth) {
    _transferOutETH(amountOut, payable(order.account));   // ⚠️ runs the trader's code
}

function _transferOutETH(uint256 _amountOut, address payable _receiver) private {
    IWETH(weth).withdraw(_amountOut);
    _receiver.sendValue(_amountOut);                      // ⚠️ forwards all remaining gas
}
```
([payout, L875](sources/OrderBook_09f77E/contracts_core_OrderBook.sol#L875) ·
[_transferOutETH](sources/OrderBook_09f77E/contracts_core_OrderBook.sol#L953-L956))

The function is `nonReentrant`, but that protects OrderBook only. The attacker re-enters a different contract, the Vault.

### 3. The Vault accepts a direct call during the window

```solidity
function increasePosition(address _account, address _collateralToken, address _indexToken, uint256 _sizeDelta, bool _isLong) external override nonReentrant {
    _validate(isLeverageEnabled, 28);   // ⚠️ on, because an order is being executed
    _validateGasPrice();
    _validateRouter(_account);          // passes: an account may act for itself
```
([Vault.increasePosition](sources/Vault_489ee0/Vault.sol#L1280-L1283))

The switch exists so that positions are opened only through GMX's own contracts, which update ShortsTracker first. It
can't tell which call the window was opened for.

### 4. ShortsTracker works with a size that it was never told about

```solidity
// ShortsTracker.getNextGlobalShortData
uint256 size = vault.globalShortSizes(_indexToken);          // ⚠️ includes the attacker's short
nextSize = _isIncrease ? size.add(_sizeDelta) : size.sub(_sizeDelta);
...
delta = size.mul(priceDelta).div(averagePrice);              // ⚠️ uses the old average for all of it
```
([ShortsTracker.getNextGlobalShortData](sources/ShortsTracker_f58eEc/contracts_core_ShortsTracker.sol#L101-L140))

### 5. GLP trusts that average

```solidity
// GlpManager.getGlobalShortDelta
uint256 averagePrice = getGlobalShortAveragePrice(_token);   // read from ShortsTracker
uint256 priceDelta   = averagePrice > _price ? averagePrice.sub(_price) : _price.sub(averagePrice);
uint256 delta        = _size.mul(priceDelta).div(averagePrice);
```
([getGlobalShortAveragePrice](sources/GlpManager_3963Ff/contracts_core_GlpManager.sol#L188-L207) ·
[getAum](sources/GlpManager_3963Ff/contracts_core_GlpManager.sol#L136-L179))

If the price is above the average, short sellers are losing. Their loss is the pool's gain, so it is added to GLP's value.

---

## Root cause — why it was possible

**OrderBook paid a trader in ETH while the Vault was open for trading.** GMX relied on one rule: every position goes
through its order contracts, so ShortsTracker always hears about it. The payout let the attacker break that rule. GMX's
own write-up names the same cause.

### How the average falls

Take the first round. The Vault has $15,373 of BTC shorts at an average of $108,758, and BTC is at $109,506.

1. The attacker opens a $90,030 short directly. Total size is now $105,403. ShortsTracker still has the old average.
2. The attacker closes it through PositionRouter. ShortsTracker multiplies the **whole** $105,403 by the gap to the old
   average, and finds a loss of $725. But the attacker's own short was opened at $109,441, and really lost only $53.
3. ShortsTracker subtracts the $53 and puts the other $672 on the $15,373 that remains. To explain a loss that large on
   so few shorts, the average must be lower: **$104,920**.

The next round starts from this wrong average, so the gap is bigger and the error grows faster:

| Round | Average before | Loss that ShortsTracker computes | Average after |
|---:|---:|---:|---:|
| 1 | $108,758 | $725 | $104,920 |
| 2 | $104,920 | $4,606 | $84,258 |
| 3 | $84,258 | $31,583 | $35,851 |
| 4 | $35,851 | $216,545 | $7,259 |
| 5 | $7,259 | $1,484,710 | **$1,122** |

The losses are calculated from the sizes and prices in the trace. They give the traced average in every round.

### How a wrong average becomes $41M

After round 5 the invented loss is about $1.5M. The attacker mints GLP at close to its normal price. Then they open one
more direct short, of $15.4M. ShortsTracker's average still isn't updated, so GLP values this new short as if it had
been opened at $1,122. The invented loss becomes 1,000 times bigger, **$1.49 billion**, and GLP's price rises with it.

### What is not the cause

- **The Vault's own average price.** The Vault updates it when a short opens and not when one closes. That is a
  weakness, but GLP didn't read this value.
- **`gmxPositionCallback`.** It runs after the window has closed. The attacker used it to queue the next order.

---

## Preconditions

- The trader is a contract, so receiving ETH runs its code. Anyone can do this.
- An open ETH long with WETH collateral. Closing part of it causes the ETH payout. The attacker used 0.1 ETH twice.
- GMX's keepers execute the orders, as they do for every user. The PoC plays the keepers with `vm.startPrank`
  ([test/gmx_exp.sol:254-267](test/gmx_exp.sol#L254-L267)). The real attacker didn't need to control them.
- A BTC price different from the average short price. A gap of 0.7% was enough to start.
- Money to mint GLP and back the last short. The PoC creates **7,538,567.62 USDC** in place of a flash loan
  ([test/gmx_exp.sol:305-306](test/gmx_exp.sol#L305-L306)) and pays it back at [:332](test/gmx_exp.sol#L332).

---

## Attack walkthrough (with on-chain numbers from the trace)

All BTC `globalShortAveragePrice` values below are the `getGlobalShortAveragePrice(BTC)` console logs in
[output.txt](output.txt) (1e30-scaled USD per BTC).

| # | PoC step | What happens | BTC `globalShortAveragePrice` |
|---|----------|--------------|------------------------------:|
| 0 | `setUp` | Fork Arbitrum @355,878,384; deal 3,001 USDC + 2 ETH; approve plugins | 1.087e35 (≈ $108,757) |
| 1 | `createOpenETHPosition`×2 + `keeperExecuteOpenETHPosition`×2 | Seed two 2.003× ETH longs (collateral 0.1 ETH each, size 5.31e32) to establish a position to close later | 1.087e35 |
| 2 | `createCloseETHPosition` | Queue an order to close half of the ETH long | 1.087e35 |
| 3 | `keeperExecuteCloseETHPosition` + `keeperExecuteCloseBTCPosition`, 5 times | The first call pays out ETH while leverage is on. `fallback()` opens a **BTC short** (9.003e34) directly on the Vault and queues its close. The second call closes the short through PositionRouter, which updates ShortsTracker ([output.txt:1337](output.txt)), then `gmxPositionCallback` queues the next ETH order | 1.087e35 → 1.049e35 → 8.43e34 → 3.59e34 → 7.26e33 → **1.122e33** |
| 4 | `isProfit = true; keeperExecuteCloseETHPosition` → `fallback` → `profitAttack` | The same ETH payout, used one last time to take the money | 1.122e33 |
| 4a | `deal 7,538,567.62 USDC` (flash loan), `mintAndStakeGlp(USDC, 6,000,000)` | Mint GLP close to its normal price, then use the other 1.54M USDC to open a 1.539e37 BTC short directly. GLP's price jumps | 1.122e33 |
| 4b | `getProfitForETH/BTC/USDC/USDE/LINK/UNI/USDT/FRAX/DAI` | For each token compute `glpAmount = (poolAmount−reserved)·price/1e12 · glpSupply / aumInUsdg` and `unstakeAndRedeemGlp` — redeeming GLP for the pool's tokens at the wrong price | — |
| 4c | `decreasePosition` BTC short to 0, then 10× FRAX mint→short→redeem loop | Squeeze remaining FRAX/USDC reserves; `glpAmount` minted grows 1.92e25 → 1.40e27 across the loop | — |
| 5 | `usdc.transfer(0x1, 7,538,567.62)` | Repay the flash loan | — |

During the redemption, `GlpManager.getGlobalShortDelta(BTC)` computed:

```
size       = 1.540e37
priceDelta = |1.122e33 − 1.095e35|  ≈ 1.084e35
delta      = size × priceDelta / 1.122e33 ≈ 1.487e39  (1e30-USD)  ⇒  ≈ $1.487 BILLION added to AUM
```

With the correct average (1.087e35), the same `delta` would have been about **$106k**.

### Profit accounting (Vault drained vs attacker received)

Vault token balances, from the `attack before` / `attack after` console logs ([output.txt](output.txt) lines
6-15 and 44-52), with approximate fork-block USD prices:

| Token | Vault before | Vault after | Drained | Attacker profit | ≈ USD drained |
|-------|-------------:|------------:|--------:|----------------:|--------------:|
| WETH | 3,646 | 437 | 3,209 | 3,209 | ~$8.51M |
| BTC/WBTC | 114 | 26 | 88 | 88 | ~$9.63M |
| USDC | 10,019,221 | 447,513 | 9,571,708 | 9,572,660 | ~$9.57M |
| USDe | 454,781 | 266,217 | 188,564 | 188,563 | ~$0.19M |
| LINK | 43,331 | 19,505 | 23,826 | 23,826 | ~$0.31M |
| UNI | 68,121 | 2,576 | 65,545 | 65,544 | ~$0.46M |
| USDT | 1,361,053 | 16,106 | 1,344,947 | 1,344,946 | ~$1.34M |
| FRAX | 11,438,272 | 1,691,768 | 9,746,504 | 9,746,504 | ~$9.75M |
| DAI | 1,356,887 | 17,162 | 1,339,725 | 1,339,724 | ~$1.34M |
| **Total** | | | | | **≈ $41.1M** |

The attacker's received amounts equal the Vault's drained amounts to ~1 unit, confirming the basket walked
straight out of the pool. **Net profit ≈ $41M**, matching the registry's recorded $41M loss.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker contract"
    participant K as "Keeper + PositionManager"
    participant OB as "OrderBook"
    participant V as "GMX Vault"
    participant ST as "ShortsTracker"
    participant G as "GLP"

    Note over ST: BTC average short price $108,758

    rect rgb(255,235,238)
    Note over A,ST: Five rounds
    loop 5 times
        K->>V: switch leverage ON
        K->>OB: executeDecreaseOrder (ETH long)
        OB->>A: send ETH, all gas
        A->>V: increasePosition (BTC short $90,030)
        Note over ST: not told about the open
        K->>V: switch leverage OFF
        K->>ST: updateGlobalShortData (close only)
        Note over ST: average falls
        K->>V: close the BTC short
        K-->>A: gmxPositionCallback: queue the next order
    end
    Note over ST: average is now $1,122
    end

    rect rgb(232,245,233)
    Note over A,G: Last ETH payout
    A->>G: mint GLP with 6,000,000 USDC
    A->>V: increasePosition (BTC short $15.4M)
    Note over G: sees a $1.49 billion gain
    A->>G: redeem GLP for every pool token
    G-->>A: about $41M in tokens
    end
```

### How one ETH payment changes the GLP price

```mermaid
flowchart TD
    A["PositionManager switches leverage ON"] --> B["OrderBook pays the trader in ETH<br/>with no gas limit"]
    B --> C["the trader's fallback() runs"]
    C --> D["Vault.increasePosition, called directly<br/>the switch is on, so it is allowed"]
    D --> E["short size grows<br/>ShortsTracker is not told"]
    E --> F["the short is closed the normal way<br/>ShortsTracker updates with a size it never saw"]
    F --> G["average short price falls<br/>$108,758 to $1,122 in 5 rounds"]
    G --> H["one more direct short of $15.4M<br/>GLP counts a $1.49 billion gain"]
    H --> I(["GLP redeemed for about $41M"])

    style B fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style E fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#ffe0b2,stroke:#ef6c00
```

### The BTC average short price, round by round

```mermaid
stateDiagram-v2
    direction LR
    [*] --> S0
    S0: "Before<br/>avg = 1.087e35"
    S1: "Iter 1<br/>avg = 1.049e35"
    S2: "Iter 2<br/>avg = 8.43e34"
    S3: "Iter 3<br/>avg = 3.59e34"
    S4: "Iter 4<br/>avg = 7.26e33"
    S5: "Iter 5<br/>avg = 1.122e33"
    S6: "Redeem GLP<br/>invented loss = ~$1.487B"

    S0 --> S1: "open+close BTC short"
    S1 --> S2: "open+close BTC short"
    S2 --> S3: "open+close BTC short"
    S3 --> S4: "open+close BTC short"
    S4 --> S5: "open+close BTC short"
    S5 --> S6: "mint GLP, open $15.4M short"
    S6 --> [*]: "repay flash loan, net +~$41M"
```

---

## Why each magic number

- **ETH long of `5.31e32` ($531, 2.003×):** needed only because closing it pays out ETH. Each round closes half of what is
  left, so the same long serves every round.
- **`triggerPrice = 1.5e33` ($1,500), trigger above:** ETH was at about $2,655, so the order could be executed at once.
- **BTC short of `9.003e34` ($90,030):** about 30 times the 3,001 USDC behind it, and almost 6 times all other BTC shorts.
  The bigger it is next to the others, the faster the average falls.
- **BTC short of `1.539e37` ($15,385,676):** exactly 10 times the 1,538,567.62 USDC left after minting. Its size sets how
  large the invented gain is.
- **`setPricesWithBitsAndExecute(650780127152856667663437440412910, …)`:** the packed prices that the keeper submitted.
  They are normal market prices. The attack didn't depend on a false price.
- **`mintAndStakeGlp(USDC, 6,000,000)`:** GLP bought before the last short, so close to its normal price.
- **`glpAmount = (poolAmount − reserved)·price/1e12 · glpSupply / aumInUsdg`:** how much GLP to redeem to take everything
  available of one token.

---

## Remediation

1. **Don't give control to a trader while leverage is enabled.** Send ETH with a small gas limit, or pay WETH, or pay
   after the window has closed.
2. **Use one re-entrancy lock for the whole system.** A lock inside OrderBook doesn't protect the Vault. PositionManager,
   OrderBook and the Vault share one operation and need one lock.
3. **Tie the permission to a caller, not to a moment.** Let the Vault accept new positions only from GMX's own contracts,
   instead of from everyone while a switch is on.
4. **Update the average where the position changes.** If the Vault told ShortsTracker about every change, no path could
   skip it.
5. **Limit what one input can do to the GLP price.** A gain many times larger than the pool, from $15M of shorts, should
   stop minting and redemption.

---

## Fix

**Pay decrease-order collateral with a 2300-gas stipend, falling back to WETH.** `PositionManager.executeDecreaseOrder` enables leverage on the Vault, calls `OrderBook.executeDecreaseOrder`, and disables it again. Inside that window the OrderBook unwrapped the released WETH collateral and paid it to the order's account with `sendValue`, which forwards all remaining gas. The patch changes only that payout in `OrderBook.sol`: it now uses `send` (2300 gas) and pays WETH instead when the account cannot take ETH within that limit. Storage layout, the external interface and every other payout are unchanged.

```diff
         // transfer released collateral to user
         if (order.collateralToken == weth) {
-            _transferOutETH(amountOut, payable(order.account));
+            _transferOutETHWithGasLimitFallbackToWeth(amountOut, payable(order.account));
         } else {
             IERC20(order.collateralToken).safeTransfer(order.account, amountOut);
         }
```

```diff
     function _transferOutETH(uint256 _amountOut, address payable _receiver) private {
         IWETH(weth).withdraw(_amountOut);
         _receiver.sendValue(_amountOut);
     }
 
+    // executeDecreaseOrder runs while PositionManager holds the Vault's leverage window open:
+    // pay the account with the 2300-gas stipend so it cannot call back into the Vault, and
+    // pay WETH instead if the account cannot take ETH within that limit
+    function _transferOutETHWithGasLimitFallbackToWeth(uint256 _amountOut, address payable _receiver) private {
+        IWETH(weth).withdraw(_amountOut);
+        if (!_receiver.send(_amountOut)) {
+            IWETH(weth).deposit{value: _amountOut}();
+            IERC20(weth).safeTransfer(_receiver, _amountOut);
+        }
+    }
+
```

**Why it stops the exploit.** Every round of the attack starts in the exploit's `fallback()`, run by this ETH payout while leverage is still enabled. From there it calls `Vault.increasePosition` directly, so the BTC shorts it opens are never recorded by `ShortsTracker`, whose average price `GlpManager.getAum` uses. With 2300 gas the fallback cannot make that call: the send fails, the exploit receives its released collateral (0.0996 ETH) as WETH, and BTC short interest and the BTC average short price (1.0876e35) stay exactly as they were. No BTC decrease request is queued, so `gmxPositionCallback` never queues the next ETH decrease order, and the next keeper round reverts on the already-executed order (`VaultPriceFeed: invalid price feed`, from the zeroed index token). Nothing is drained: every Vault balance is at least what it was, and the exploit keeps its 3,001 USDC and gains none. On the original code the same contract drives the average down to 1.1222e33 and nets 9,569,659.68 USDC plus 3,209 WETH, 9.75M FRAX and the other basket tokens.

**Provenance.** GMX's write-up ([GLP funds on Arbitrum fully recovered](https://gmxio.substack.com/p/glp-funds-on-arbitrum-fully-recovered)) gives the cause as a re-entrancy from `OrderBook`. Its link points at this collateral payout. `OrderBook`'s `nonReentrant` only covers OrderBook's own functions, so the attacker could call `Vault.increasePosition` directly instead of through PositionRouter/PositionManager, which keep the average short price correct. GMX's response was operational: GMX v1 trading, order execution and GLP minting/redemption were disabled. The `gmx-contracts` repository has no code fix for this bug, so this code fix is ours. It applies GMX's own pattern for ETH payouts in the same deployment: `BasePositionManager._transferOutETHWithGasLimitIgnoreFail` sends with the 2300-gas stipend. The one difference is that a failed send here pays WETH rather than leaving the ETH stuck in the OrderBook. Only this payout changes. It is the only ETH sent to an order's account while leverage is enabled: swap orders run outside the window, and execution fees go to the keeper's chosen receiver. Note that `GlpManager.getGlobalShortAveragePrice` reads `ShortsTracker`'s average at the fork block (`isGlobalShortDataReady` = true, full weight), not the Vault's. GMX's analysis puts the cause in the re-entrant direct `Vault.increasePosition` that bypasses `ShortsTracker`.

**Verified with Foundry.** Patched source: [patch/src/contracts/core/OrderBook.sol](patch/src/contracts/core/OrderBook.sol). Its runtime ([patch/runtime/](patch/runtime/), built by [patch/build-runtime.py](patch/build-runtime.py) with solc 0.6.12, optimizer runs 1, the settings under which the verified source reproduces the on-chain bytecode exactly) is etched over the OrderBook in [test/gmx_patch.sol](test/gmx_patch.sol). The test replays the PoC's own exploit contract (`ContractTest`).

```bash
_shared/run_poc.sh 2025-07-gmx_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_drainsVault` (control, original code) | PASS: BTC average short price 1.0876e35 → 1.1222e33; attacker +9,569,659.68 USDC; Vault −3,209.18 WETH, −9,571,707.31 USDC, −9,746,504.07 FRAX |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: no ETH reaches `fallback()`, the 0.0996 collateral is paid as WETH; BTC short size and average (1.0876e35) unchanged; next round reverts; all 9 Vault balances ≥ before, attacker USDC unchanged |
| `test_patched_eoaTraderClosesLongForEth` (functionality) | PASS: an EOA opens a 0.1 ETH long via the OrderBook, closes half and receives the released 0.0498 in native ETH, no WETH |
| `test_patched_contractAccountPaidInWeth` (functionality) | PASS: a contract account whose `receive()` needs more than 2300 gas gets the 0.0498 as WETH; the OrderBook keeps nothing beyond paying the keeper fee |

The EVM Playground on this page has no Patched mode: the fix is in GMX's OrderBook, and the Playground has no source view for that contract. The patch is verified with Foundry only.

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many unrelated PoCs
that fail under a whole-project `forge build`):

```bash
_shared/run_poc.sh 2025-07-gmx_exp -vvvvv
```

- RPC: an **Arbitrum archive** endpoint is required (fork block 355,878,384). `foundry.toml` uses
  `https://arbitrum.drpc.org` (the originally-rotated Infura key
  <redacted> returned HTTP 401 "project ID does not have access to this network" for Arbitrum and was swapped).
- The run forks Arbitrum and replays ~31.4M gas of position opens/closes; it takes ~4 minutes.
- Result: `[PASS] testExploit()` — the Vault is drained across all 9 basket tokens (~$41M of value moved to the
  attacker).

Expected tail:

```
Ran 1 test for test/gmx_exp.sol:ContractTest
[PASS] testExploit() (gas: 31384491)
...
  -------- attack after --------
  eth balance of vault =  437
  btc balance of vault =  26
  usdc balance of vault =  447513
  ...
Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 257.37s
```

---

*Reference: GMX official postmortem — https://x.com/GMX_IO/status/1943336664102756471 (GMX v1, Arbitrum, ~$42M; DeFiHackLabs registry records $41M).*

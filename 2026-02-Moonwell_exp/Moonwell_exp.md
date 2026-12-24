# Moonwell cbETH Oracle Incident — cbETH/ETH Exchange Rate Read as a Dollar Price

> **Vulnerability classes:** vuln/oracle/wrong-feed · vuln/oracle/missing-validation

> A governance change connected Moonwell's cbETH market to Chainlink's **cbETH/ETH exchange rate**
> (1.1227 ETH per cbETH). The oracle used that number as a **dollar** price, so cbETH was worth **$1.12**
> instead of **$2,206.68**. A liquidator repaid **0.1299 WETH (~$255)** and seized **242.68 cbETH
> (~$535K)**. Across the protocol the same mistake produced ~$1.78M of bad debt.

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [ChainlinkOracle](sources/ChainlinkOracle_EC942b/src_core_Oracles_ChainlinkOracle.sol),
> [ChainlinkOEVWrapper](sources/ChainlinkOEVWrapper_67996D/src_oracles_ChainlinkOEVWrapper.sol),
> [Comptroller seize math](sources/Comptroller_73D8A3/src_core_Comptroller.sol#L629-L656).

---

## Key info

| | |
|---|---|
| **Loss** | ~**$1.78M** protocol-wide bad debt (cbETH $1.03M, WETH $479K, USDC $233K, EURC, cbBTC, cbXRP, DAI, USDS, AERO, MORPHO, wstETH). This single PoC tx nets **272.296 WETH** profit. |
| **Vulnerable contract** | Moonwell `ChainlinkOracle` — [`0xEC942bE8A8114bFD0396A5052c36027f2cA6a9d0`](https://basescan.org/address/0xEC942bE8A8114bFD0396A5052c36027f2cA6a9d0#code) (Base). The cbETH feed set by MIP-X43 is the `ChainlinkOEVWrapper` [`0x67996D1ff7a3711a91E2839d1059Fcb950C0495D`](https://basescan.org/address/0x67996D1ff7a3711a91E2839d1059Fcb950C0495D#code), which reads the Chainlink `CBETH / ETH` aggregator `0x08F9654349B33B955133b28e35dbEcCe9950c219`. |
| **Victim (liquidated borrower)** | `0x4C1A699166CD60473040d0618C47Ad82251B9D0f` — held cbETH collateral in `mcbETH`, borrowed 2,227.59 WETH from `mWETH`. |
| **Markets involved** | `mWETH` [`0x628ff693426583D9a7FB391E54366292F509D457`](https://basescan.org/address/0x628ff693426583D9a7FB391E54366292F509D457), `mcbETH` [`0x3bf93770f2d4a794c3d9EBEfBAeBAE2a8f09A5E5`](https://basescan.org/address/0x3bf93770f2d4a794c3d9EBEfBAeBAE2a8f09A5E5), Comptroller/Unitroller [`0xfBb21d0380beE3312B33c4353c8936a0F13EF26C`](https://basescan.org/address/0xfBb21d0380beE3312B33c4353c8936a0F13EF26C) |
| **Attacker EOA** | `0x0100ab3021dE6e00c39BE16424472164c281C308` |
| **Attacker contract** | `0x083CfA7FD187Be983ce5D519fE7ae78357779998` (PoC redeploys it; in-trace `0x5615dEB7…23b72f`) |
| **Funding pools** | Aerodrome CL WETH/USDC pool `0x861A2922bE165a5Bd41b1E482B49216b465e1B5F` (flash loan), Aerodrome CL cbETH/WETH pool `0x47cA96Ea59C13F72745928887f84C9F52C3D7348` (cbETH→WETH exit swap) |
| **Attack tx** | `0x2f4ff77c77ce2a52c80fcd59a4cac4b05f4285afe1f3b92118b0a004a325953c` |
| **Chain / block / date** | Base / ≈ block **42,194,664** (block ts `1771178675`) / **2026-02-15** |
| **Compiler** | Oracle `v0.8.19`, OEV wrapper / mTokens compiled with their own pragmas; PoC `^0.8.23` (`evm_version=cancun`) |
| **Bug class** | Wrong feed, wrong unit — an ETH-denominated exchange rate used as a USD price. No sanity bound caught the ~1,966× error |
| **References** | Post-mortem [MIP-X43 cbETH oracle incident summary](https://forum.moonwell.fi/t/mip-x43-cbeth-oracle-incident-summary/2068) · [Recovery plan](https://forum.moonwell.fi/t/recovery-plan-cbeth-incident-and-moonwell-apollo-onboarding/2084) · [pashov](https://x.com/pashov/status/2023872510077616223) |

---

## TL;DR

Moonwell, a Compound-style lending market on Base, read an exchange rate as if it were a dollar price. Governance proposal MIP-X43 pointed the cbETH market at Chainlink's **cbETH/ETH** feed, which says how much *ETH* one cbETH is worth. The oracle expected *dollars* and never multiplied by the ETH price.

The feed answered `1122662744874806300`, meaning 1.1227 ETH per cbETH. That was correct. Moonwell read it as **$1.1227**. The right price was 1.1227 × $1,965.58 = **$2,206.68**, so cbETH was undervalued by the full price of ETH, about **1,966×**.

This broke liquidation in two ways. Healthy borrowers with cbETH collateral suddenly looked insolvent, and a liquidator was given ~1,966× too much collateral for each dollar repaid:

```
seizeTokens = repayAmount × (liquidationIncentive × priceBorrowed) / (priceCollateral × exchangeRate)
```

([`liquidateCalculateSeizeTokens`](sources/Comptroller_73D8A3/src_core_Comptroller.sol#L629-L656))

The attacker:

1. Flash-borrows **0.129906 WETH** from an Aerodrome CL pool.
2. Calls `mWETH.liquidateBorrow(victim, 0.1299 WETH, mcbETH)`. This repays ~$255 of the victim's 2,227.59 WETH debt and **seizes almost the victim's entire cbETH position** (`1,245,281,245,597` of `1,245,405,786,250` mcbETH).
3. Redeems the seized mcbETH for **242.68 cbETH**.
4. Swaps 242.68 cbETH → **272.43 WETH** on Aerodrome.
5. Repays the flash loan (0.12991798 WETH) and keeps **272.296 WETH** (≈ $535K).

The market itself was never confused: Aerodrome paid 1.1226 WETH per cbETH, the same rate the Chainlink feed reported.

## Background — what Moonwell is

Moonwell is an over-collateralised lending market on Base, forked from Compound v2 / Benqi:

- Users supply assets to `mToken` markets (`mWETH`, `mcbETH`, `mUSDC`, …) and may borrow against them.
- The `Comptroller` (behind the `Unitroller` proxy) enforces collateral factors, decides who is
  liquidatable (`getAccountLiquidity`), and computes how much collateral a liquidator seizes
  (`liquidateCalculateSeizeTokens`).
- All USD pricing comes from a single `PriceOracle` — here the `ChainlinkOracle` at
  `0xEC942b…`. For each market it looks up a feed by the underlying token's **symbol string**
  (e.g. `"cbETH"`). **Every feed must answer in US dollars.** Nothing in the code checks that.
- For some assets the configured "feed" is not a raw Chainlink aggregator but a **`ChainlinkOEVWrapper`** —
  Moonwell's mechanism to capture Oracle-Extractable-Value: it deliberately serves the *previous*
  round's price unless a liquidator has paid to "unlock" the fresh round. It passes the price through
  in whatever unit the feed behind it uses.
- Chainlink publishes no direct dollar feed for some tokens. For a liquid-staking token such as cbETH
  there is an **exchange-rate feed** in ETH. A lending market has to combine it with ETH/USD:
  `cbETH/ETH × ETH/USD`. Moonwell had used such a **composite oracle** for cbETH, and went back to it
  after the incident.

The liquidation path is the standard Compound flow: `mWETH.liquidateBorrow` →
[`liquidateBorrowFresh`](sources/ChainlinkOracle_EC942b/src_core_MToken.sol#L968-L1037) →
`Comptroller.liquidateBorrowAllowed` (checks shortfall + close factor) →
`Comptroller.liquidateCalculateSeizeTokens` (computes seized collateral) → `mcbETH.seize`.

---

## The vulnerable code

### 1. `getPrice()` treats every feed answer as dollars (the root cause)

[`ChainlinkOracle.getPrice`](sources/ChainlinkOracle_EC942b/src_core_Oracles_ChainlinkOracle.sol#L74-L92):

```solidity
function getPrice(MToken mToken) internal view returns (uint256 price) {
    EIP20Interface token = EIP20Interface(MErc20(address(mToken)).underlying());

    if (prices[address(token)] != 0) {
        price = prices[address(token)];
    } else {
        price = getChainlinkPrice(getFeed(token.symbol()));   // ← for "cbETH" this is now an ETH rate
    }
    ...
}
```

`getFeed("cbETH")` returns whatever address governance configured. After MIP-X43 that was a wrapper around
the aggregator `0x08F9…c219`, whose `description()` is `CBETH / ETH`. The answer goes straight out as a
USD price. The multiplication by ETH/USD is missing.

### 2. The decimals handling hides the mistake, and no bound catches it

[`ChainlinkOracle.getChainlinkPrice`](sources/ChainlinkOracle_EC942b/src_core_Oracles_ChainlinkOracle.sol#L97-L113):

```solidity
function getChainlinkPrice(AggregatorV3Interface feed) internal view returns (uint256) {
    (, int256 answer, , uint256 updatedAt, ) = AggregatorV3Interface(feed).latestRoundData();
    require(answer > 0, "Chainlink price cannot be lower than 0");
    require(updatedAt != 0, "Round is in incompleted state");

    // Chainlink USD-denominated feeds store answers at 8 decimals
    uint256 decimalDelta = uint256(18).sub(feed.decimals());
    if (decimalDelta > 0) { return uint256(answer).mul(10 ** decimalDelta); }
    else { return uint256(answer); }
}
```

The comment states the assumption: these are USD feeds with 8 decimals. The WETH feed fits it
(`196558018952`, 8 decimals, [output.txt:1723-1737](output.txt#L1723-L1737)). The cbETH feed reports **18**
decimals ([output.txt:1661-1671](output.txt#L1661-L1671)), which is how Chainlink publishes ETH-denominated
rates. The code adapts to the different precision without complaint and returns `1.1227e18`. A correctly
scaled number in the wrong unit looks just like a price.

There is also no minimum price, no comparison with the previous price and no comparison with ETH. Any of
these would have refused a cbETH price of $1.12. The OEV wrapper checks only sign, completeness and round
order
([`_validateRoundData`](sources/ChainlinkOEVWrapper_67996D/src_oracles_ChainlinkOEVWrapper.sol#L519-L528)).
Such a bound would have limited the damage; it would not have made the price right.

### 3. The seize formula divides by the (mispriced) collateral price

[`Comptroller.liquidateCalculateSeizeTokens`](sources/Comptroller_73D8A3/src_core_Comptroller.sol#L629-L656):

```solidity
uint priceBorrowedMantissa   = oracle.getUnderlyingPrice(MToken(mTokenBorrowed));   // WETH = 1965.58e18
uint priceCollateralMantissa = oracle.getUnderlyingPrice(MToken(mTokenCollateral)); // cbETH = 1.1227e18  ⚠️
...
numerator   = liquidationIncentiveMantissa × priceBorrowedMantissa;
denominator = priceCollateralMantissa × exchangeRateMantissa;       // ⚠️ ~1,966× too small
ratio       = numerator / denominator;
seizeTokens = ratio × actualRepayAmount;                            // ⚠️ ~1,966× too much cbETH seized
```

Because `priceCollateral` is ~1,966× too small, the liquidator receives ~1,966× the collateral they
should for a given repayment. The formula itself is standard Compound and correct.

### 4. The liquidation gate uses the same wrong price

[`Comptroller.liquidateBorrowAllowed`](sources/Comptroller_73D8A3/src_core_Comptroller.sol#L394-L424) only
requires `shortfall > 0`. At the correct price the victim was healthy, with **$285,067** of spare liquidity.
With cbETH at $1.12 their cbETH counted for almost nothing, their other collateral no longer covered the
debt, and the account showed a **$161,937** shortfall (both figures from
[test/Moonwell_patch.sol](test/Moonwell_patch.sol)). That was enough to open it for liquidation.

---

## Root cause — why it was possible

**A price without its unit.** The cbETH market was configured with a feed that answers in ETH, and the
oracle reads every feed as dollars. The missing step is one multiplication, `cbETH/ETH × ETH/USD`. The
Chainlink feed was accurate and up to date; nothing was manipulated and no off-chain system failed.
Moonwell's own
[incident summary](https://forum.moonwell.fi/t/mip-x43-cbeth-oracle-incident-summary/2068) gives this
cause.

Four things let one configuration line become a $1.78M loss:

1. **The oracle cannot tell units apart.** `setFeed(symbol, feed)` accepts any feed. The contract never
   reads `description()`, although it says `CBETH / ETH` in plain text.
2. **The change was not tested against a real price.** Reading the cbETH price once on a fork after the
   proposal would have shown $1.12.
3. **No sanity bound.** cbETH trades close to ETH. A cbETH price of $1.12 next to an ETH price of $1,965
   is impossible, and nothing compared them.
4. **Liquidation math multiplies the error.** `seizeTokens` is inversely proportional to the collateral
   price, so a price that is ~1,966× too low hands out ~1,966× too much collateral. Anyone could collect
   it as soon as the proposal took effect.

## Preconditions

- The cbETH market's feed returns the cbETH/ETH rate, and the oracle uses it as USD. This was the live
  configuration after MIP-X43.
- A target account holds cbETH collateral in `mcbETH` and owes WETH (or another asset). At the wrong price
  it must show `shortfall > 0`. The PoC asserts the exact victim debt
  `mWETH.borrowBalanceCurrent(victim) == 2_227_585_181_466_568_852_543` before proceeding
  ([Moonwell_exp.sol:88](test/Moonwell_exp.sol#L88)).
- A small amount of WETH for the repayment. It is flash-loaned and returned in the same transaction, so the
  attacker risks no capital.

## Attack walkthrough (ground-truth numbers from the trace)

All values are taken directly from [output.txt](output.txt). cbETH/mcbETH and WETH are 18-decimal;
mcbETH (the receipt token) is 8-decimal.

| # | Step | Concrete value (from trace) | Source |
|---|------|------------------------------|--------|
| 0 | Victim debt check | `borrowBalanceCurrent(victim) = 2,227,585,181,466,568,852,543` = **2,227.59 WETH** | [L1580-L1583](output.txt#L1580) |
| 1 | Flash-borrow WETH from Aerodrome WETH/USDC CL pool | `flash(amount0 = 129,906,284,941,311,087)` = **0.129906 WETH** | [L1584](output.txt#L1584) |
| 2 | Oracle reads cbETH during `liquidateBorrowAllowed` | **`1,122,662,744,874,806,300`** = 1.1227 **ETH** per cbETH, used as **$1.1227** | [L1655-L1671](output.txt#L1655) |
| 3 | Oracle reads WETH price | WETH = **`1,965,580,189,520,000,000,000` ($1,965.58)** | [L1716-L1737](output.txt#L1737) |
| 4 | Approve + `mWETH.liquidateBorrow(victim, 0.1299 WETH, mcbETH)` | repayAmount = **0.129906 WETH** | [L1623-L1628](output.txt#L1623) |
| 5 | Seize math (`liquidateCalculateSeizeTokens`) re-reads WETH $1,965.58 / cbETH $1.1227 | seizeTokens = **`1,245,281,245,597`** mcbETH (≈ victim's full `1,245,405,786,250`) | [L2131-L2199](output.txt#L2131) |
| 6 | `mcbETH.seize` transfers collateral to attacker (after ~3% protocol seize share) | attacker mcbETH = **`1,207,922,808,230`** | [L2253, L2273](output.txt#L2253) |
| 7 | `mcbETH.redeem(1,207,922,808,230)` → underlying cbETH | redeemAmount = **`242,681,146,382,025,215,739`** = **242.68 cbETH** | [L2315](output.txt#L2315) |
| 8 | Swap 242.68 cbETH → WETH on Aerodrome cbETH/WETH CL pool | WETH out = **`272,426,378,140,706,009,111`** = **272.43 WETH** | [L2359-L2383](output.txt#L2359) |
| 9 | Repay flash loan (principal + fee) | `129,906,284,941,311,087 + 11,691,565,644,718` = **`129,917,976,506,955,805`** = 0.12991798 WETH | [L2390, L2422](output.txt#L2390) |
| 10 | Unwrap WETH → ETH to attacker | **`272,296,460,164,199,053,306`** = **272.296 ETH** | [L2397-L2405](output.txt#L2397) |

**Why the numbers line up:** the repayment is worth 0.129906 × $1,965.58 = $255.34. With the 10%
liquidation bonus, the *correct* price of $2,206.68 gives $255.34 × 1.10 ÷ $2,206.68 = **0.127 cbETH**. The
wrong price of $1.1227 gives $255.34 × 1.10 ÷ $1.1227 = **250.19 cbETH**. The protocol keeps 3% of what is
seized, which leaves exactly the **242.68 cbETH** redeemed. The attacker turns ~$255 of WETH into ~$535K of
cbETH.

### Profit / loss accounting (WETH terms)

| Direction | Amount (WETH) | Note |
|---|---:|---|
| Flash-loan principal in | 0.129906 | borrowed from Aerodrome, repaid same tx |
| Repaid to `mWETH` (liquidation) | 0.129906 | covers ~0.0058% of the victim's 2,227.59 WETH debt |
| cbETH seized → redeemed | 242.68 cbETH | ≈ $535.5K fair value, "bought" for ~$255 |
| cbETH sold → WETH received | +272.43 | via Aerodrome cbETH/WETH pool |
| Flash-loan repay (principal + fee) | −0.12992 | fee = 11,691,565,644,718 wei |
| **Net attacker profit** | **+272.296 WETH (≈ $535K)** | trace `Attacker After exploit ETH Balance = 272.296` |

This single liquidation is one slice of the broader incident; across all cbETH-collateralised positions
the protocol absorbed **~$1.78M of bad debt** (per the PoC header and MIP-X43).

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker contract"
    participant FP as "Aerodrome WETH/USDC pool"
    participant MW as "mWETH market"
    participant CT as "Comptroller"
    participant OR as "ChainlinkOracle + OEV wrapper"
    participant MC as "mcbETH market"
    participant XP as "Aerodrome cbETH/WETH pool"

    Note over OR: cbETH feed answers 1.1227 ETH, read as $1.1227 (true $2,206.68)<br/>WETH correctly $1,965.58

    A->>FP: flash(0.129906 WETH)
    FP-->>A: uniswapV3FlashCallback(...)

    A->>MW: liquidateBorrow(victim, 0.1299 WETH, mcbETH)
    MW->>CT: liquidateBorrowAllowed(...)
    CT->>OR: getUnderlyingPrice(mcbETH)
    OR-->>CT: $1.1227  (ETH rate used as USD)
    Note over CT: healthy victim shows a $161,937 shortfall -> liquidatable
    MW->>CT: liquidateCalculateSeizeTokens(0.1299 WETH)
    CT->>OR: price WETH / price cbETH
    OR-->>CT: 1965.58 / 1.1227
    CT-->>MW: seizeTokens = 1,245,281,245,597 mcbETH (~ full position)
    MW->>MC: seize(attacker, victim, seizeTokens)
    MC-->>A: 1,207,922,808,230 mcbETH

    A->>MC: redeem(1,207,922,808,230)
    MC-->>A: 242.68 cbETH

    A->>XP: swap(242.68 cbETH -> WETH)
    XP-->>A: 272.43 WETH

    A->>FP: transfer(0.12991798 WETH)  %% repay principal + fee
    A->>A: withdraw -> 272.296 ETH profit
```

### From one wrong unit to an emptied position

```mermaid
flowchart TD
    S0["Before MIP-X43<br/>cbETH = cbETH/ETH x ETH/USD = $2,206.68<br/>victim healthy: $285,067 of liquidity"]
    S1["After MIP-X43<br/>feed answers 1.1227 (ETH per cbETH)<br/>oracle reports $1.1227"]
    S2["Comptroller's view<br/>cbETH collateral counts for almost nothing<br/>victim shortfall $161,937"]
    S3["Seize math<br/>collateral price ~1,966x too small<br/>so ~1,966x too much collateral per dollar repaid"]
    S4["Liquidate 0.1299 WETH (~$255)<br/>seize 1,245,281,245,597 mcbETH<br/>almost the whole position"]
    S5["Redeem 242.68 cbETH<br/>swap to 272.43 WETH<br/>repay flash loan 0.12992 WETH<br/>profit 272.296 ETH"]

    S0 -->|"wrong feed configured"| S1
    S1 -->|"only checks answer > 0"| S2
    S2 --> S3
    S3 -->|"sized to the victim's balance"| S4
    S4 --> S5

    style S1 fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
    style S3 fill:#ffe0b2,stroke:#ef6c00,stroke-width:2px,color:#1a1a1a
    style S5 fill:#c8e6c9,stroke:#2e7d32,color:#1a1a1a
```

### Where the conversion is missing

```mermaid
flowchart TD
    Feed["Chainlink CBETH / ETH answers 1.1227<br/>ETH per cbETH, correct"]
    Feed -->|"what the oracle did"| L["used as $1.1227"]
    Feed -->|"what it should do"| R["multiply by ETH / USD<br/>1.1227 x $1,965.58"]
    L --> Boom["$255 repaid<br/>~$535K of cbETH seized"]
    R --> Good["$2,206.68<br/>victim healthy, liquidation refused"]

    style L fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
    style Boom fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
    style Good fill:#c8e6c9,stroke:#2e7d32,color:#1a1a1a
```

---

## Why each magic number

- **`borrowBalanceCurrent(victim) == 2,227,585,181,466,568,852,543`** — the PoC asserts the exact victim
  debt so the run is pinned to the on-chain state at the fork tx.
- **flash `129,906,284,941,311,087` WETH (0.129906)** — sized so that the resulting `seizeTokens`
  (`1,245,281,245,597`) is just below the victim's mcbETH balance (`1,245,405,786,250`); i.e. repay the
  largest amount that still seizes ≤ 100% of the position (and stays under the close-factor `maxClose`),
  draining it to the wei.
- **`mcbETH.balanceOf(this) == 1,207,922,808,230`** — the seized amount net of the protocol's seize share
  (the `seizeTokens` minus the `37,358,437,367` added to mcbETH reserves at [L2254-L2255](output.txt#L2254)).
- **swap `sqrtPriceLimitX96 = 4_295_128_740`** — the Uniswap-V3/Aerodrome min sqrt-price limit
  (`MIN_SQRT_RATIO + 1`) for a `zeroForOne` (cbETH→WETH) swap, i.e. "accept any price."
- **`amount0Delta == 242_681_146_382_025_215_739`** asserted in `uniswapV3SwapCallback` — the exact cbETH
  the pool pulls (242.68 cbETH), confirming the redeem produced precisely that.
- **repay `amount + amount0Delta == 129_917_976_506_955_805`** — flash principal `0.129906` + fee
  `11,691,565,644,718` wei.

---

## Remediation

1. **Convert the rate to dollars.** Price cbETH as `cbETH/ETH × ETH/USD`, either with a composite oracle
   (Moonwell's fix) or inside `ChainlinkOracle` (the patch below).
2. **Make the unit part of the configuration.** `setFeed` should read the feed's `description()` and
   `decimals()` and reject a feed that is not quoted in USD, unless a second feed for the conversion is
   given with it.
3. **Test the price, not only the call.** Every proposal that changes a feed should run on a fork and
   compare each affected market's price before and after. A change of more than a few percent should fail
   the test.
4. **Add bounds for correlated assets.** Check liquid-staking tokens against the ETH price, and refuse a
   price outside a narrow band. This limits any future feed mistake, whatever its cause.
5. **Be able to stop liquidations quickly.** A wrong price is exploited in seconds, while a governance fix
   takes days. A guardian that can pause liquidations for one market closes that gap.

---

## Fix

**Convert ETH-quoted feeds to USD with the ETH/USD price.** `ChainlinkOracle.getPrice()` now reads the
feed's `description()`; a feed quoted in ETH (here `CBETH / ETH`) is multiplied by the ETH/USD price of the
`WETH` feed, so cbETH is priced as cbETH/ETH × ETH/USD. USD-quoted feeds and Moonwell's composite oracles
(which have no `description()`) are priced exactly as before. No storage, constructor or interface change.

```diff
         if (prices[address(token)] != 0) {
             price = prices[address(token)];
         } else {
-            price = getChainlinkPrice(getFeed(token.symbol()));
+            AggregatorV3Interface feed = getFeed(token.symbol());
+            price = getChainlinkPrice(feed);
+            // an ETH-quoted feed ("CBETH / ETH") is an exchange rate, not a USD
+            // price: convert it with the ETH/USD feed (cbETH/ETH x ETH/USD)
+            if (isQuotedInEth(feed)) {
+                price = price.mul(getChainlinkPrice(getFeed("WETH"))).div(1e18);
+            }
         }
@@
+    /// @notice True if the feed's description names ETH as the quote asset
+    /// ("CBETH / ETH"); such a feed must be multiplied by ETH/USD
+    /// @param feed The Chainlink feed to check
+    function isQuotedInEth(
+        AggregatorV3Interface feed
+    ) internal view returns (bool) {
+        try feed.description() returns (string memory desc) {
+            bytes memory d = bytes(desc);
+            bytes memory quote = " / ETH";
+            if (d.length < quote.length) return false;
+            for (uint256 i = 0; i < quote.length; i++) {
+                if (d[d.length - quote.length + i] != quote[i]) return false;
+            }
+            return true;
+        } catch {
+            return false; // e.g. composite oracles have no description()
+        }
+    }
```

**Why it stops the exploit.** The cbETH feed answers `1122662744874806300`, which is ETH per cbETH (1.1227),
not dollars. The patched oracle multiplies it by ETH/USD ($1,965.58) and prices cbETH at **$2,206.68**
instead of $1.12. At that price the victim's account has **$285,067 of liquidity and no shortfall** (the
original code reported a $161,937 shortfall), so the Comptroller rejects `liquidateBorrow()` (error 3,
`COMPTROLLER_REJECTION`) and nothing is seized. The attack contract then redeems 0 mcbETH, the Aerodrome
pool rejects the 0-cbETH swap with `AS`, and the whole transaction reverts: no profit, and the victim keeps
all 1,245,405,786,250 mcbETH.

**Provenance.** Moonwell's [post-mortem](https://forum.moonwell.fi/t/mip-x43-cbeth-oracle-incident-summary/2068)
gives the cause: MIP-X43 put the cbETH market on an OEV wrapper over the Chainlink cbETH/ETH exchange-rate
feed, and the oracle used that raw rate as a USD price without multiplying by ETH/USD. The feed itself was
not faulty.
Moonwell's response was a configuration change,
[MIP-B57](https://github.com/moonwell-fi/moonwell-contracts-v2/blob/main/proposals/mips/mip-b57/b57.md):
`setFeed("cbETH", cbETH_COMPOSITE_ORACLE)`, restoring the Chainlink cbETH/ETH × ETH/USD composite. That
oracle has no code or state in this PoC's fork dump, so this patch is the code form of the same fix: the
same composition, applied in `ChainlinkOracle` to any feed that says it is quoted in ETH. The code change is
ours, not Moonwell's. The Chainlink aggregator's description (`CBETH / ETH`, storage slot `0x30`) was read
from Base at block 42,194,663 and is set in the Playground overlay and the test, because the vulnerable
code never reads it and the sparse fork dump does not contain it.

**Verified with Foundry.** Patched source: [patch/src/src/core/Oracles/ChainlinkOracle.sol](patch/src/src/core/Oracles/ChainlinkOracle.sol);
test: [test/Moonwell_patch.sol](test/Moonwell_patch.sol) (it etches `patch/runtime/0xec942be8a8114bfd0396a5052c36027f2ca6a9d0.hex`,
the same bytes the Playground runs).

```bash
_shared/run_poc.sh 2026-02-Moonwell_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_liquidationSeizesCollateral` (control, original code) | PASS: cbETH priced at $1.1227; attacker nets 272.296 ETH; victim mcbETH 1,245,405,786,250 → 124,540,653 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `AS`; attacker gets 0 ETH; victim's mcbETH and WETH debt unchanged; a direct 0.1299 WETH `liquidateBorrow()` returns error 3 and seizes nothing |
| `test_patched_cbEthPricedInUsd` (functionality) | PASS: cbETH = cbETH/ETH × ETH/USD = $2,206.68; WETH, USDC and the wstETH/rETH composite prices unchanged; victim shortfall $161,937 → 0, liquidity $285,067 |

The folder's original `test/Moonwell_exp.sol` fails in `setUp()` with `CreateCollision` on the offline
state (the dump already holds the attack contract at its CREATE address), with or without the patch test;
the patch test deploys the same attack with CREATE2 and the Playground's softened amount checks (the
offline state yields a swap amount 1 wei off the live-RPC trace).

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" jumps to the line in `getPrice()` where the cbETH/ETH
rate is multiplied by ETH/USD.

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has other PoCs
that don't compile under a whole-project `forge build`):

```bash
_shared/run_poc.sh 2026-02-Moonwell_exp -vvvvv
```

- RPC: a **Base archive** endpoint is required (the PoC forks at the exact attack tx). The configured
  `base = https://base-mainnet.public.blastapi.io` serves the historical state; resolving the fork at
  the transaction takes **~14 minutes** in this run, so allow a generous timeout.
- Result: `[PASS] testExploit()` with `Attacker After exploit ETH Balance: 272.296…`.

Expected tail:

```
Ran 1 test for test/Moonwell_exp.sol:Moonwell_exp
[PASS] testExploit() (gas: 1980812)
  Attacker Before exploit ETH Balance: 0.000000000000000000
  Attacker After exploit ETH Balance: 272.296460164199053306
Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 857.14s
```

---

*Sources downloaded to [`sources/`](sources/): `ChainlinkOracle` (vulnerable), `ChainlinkOEVWrapper`
(cbETH feed), `Comptroller` + `Unitroller` (seize math), `mWETH` / `mcbETH` delegators, and the cbETH
proxy. Full trace in [`output.txt`](output.txt); PoC in [`test/Moonwell_exp.sol`](test/Moonwell_exp.sol).*

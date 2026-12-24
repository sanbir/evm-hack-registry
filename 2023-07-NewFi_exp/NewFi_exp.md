# NewFi / StakedV3 Exploit — Flash-Loan Price Manipulation of an Unprotected Internal V3 Swap

> **Vulnerability classes:** vuln/oracle/price-manipulation · vuln/defi/slippage · vuln/governance/flash-loan-attack

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many PoCs
> that do not whole-compile, so this one is extracted standalone).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source (multi-file blob): [sources/StakedV3_b8dc09/StakedV3.sol](sources/StakedV3_b8dc09/StakedV3.sol)
> (extracted single-file copy: [sources/StakedV3_b8dc09/_StakedV3_extracted.sol](sources/StakedV3_b8dc09/_StakedV3_extracted.sol)).

---

## Key info

| | |
|---|---|
| **Loss** | ~$31K — **30,473.19 BUSD** net profit to the attacker |
| **Vulnerable contract** | `StakedV3` — [`0xB8dC09Eec82CaB2E86C7EdC8DD5882dd92d22411`](https://bscscan.com/address/0xb8dc09eec82cab2e86c7edc8dd5882dd92d22411#code) |
| **Victim pool** | PancakeSwap V3 **USDT/BUSD 0.01%** pool — `0x4f3126d5DE26413AbDCF6948943FB9D0847d9818` (StakedV3's farmed LP position, tokenId `138703`) |
| **Attacker EOA** | [`0x3a10408fd7a2b2a43bd14a17c0d4568430b93132`](https://bscscan.com/address/0x3a10408fd7a2b2a43bd14a17c0d4568430b93132) |
| **Attacker contract** | [`0x18703a4fd7b3688607abf25424b6ab304def2512`](https://bscscan.com/address/0x18703a4fd7b3688607abf25424b6ab304def2512) |
| **Attack tx** | [`0x557628123d137ea49564e4dccff5f5d1e508607e96dd20fe99a670519b679cb5`](https://bscscan.com/tx/0x557628123d137ea49564e4dccff5f5d1e508607e96dd20fe99a670519b679cb5) |
| **Chain / block / date** | BSC / fork at **30,043,573** / ~July 17, 2023 |
| **Compiler (victim)** | Solidity `v0.8.10+commit.fc410830`, optimizer **200 runs** |
| **Bug class** | Flash-loan oracle/AMM price manipulation of an internal swap with **no slippage protection** + retail-supplied `amountOutMinimum` |

---

## TL;DR

`StakedV3` is a "single-token deposit, auto-Farm" wrapper around a PancakeSwap V3 concentrated-liquidity
position. When a user calls `Invest(...)`, the contract reads the **live, on-chain spot price** of its
managed V3 pool (`slot0()` / `QuoterV2`) to decide how much of the deposited token to swap into the
paired token, then re-mints liquidity. Every internal swap is routed through
[`_swap()`](sources/StakedV3_b8dc09/_StakedV3_extracted.sol#L828-L884), whose `amountOutMinimum` /
`amountInMaximum` is derived from a **caller-controlled `quoteAmount`** (here passed as `2`), giving the
protocol **effectively zero slippage protection**.

The attacker:

1. **Flash-borrows ~13.25M BUSD** across three PancakeSwap V3 pairs.
2. **Swaps 12,000,000 BUSD → USDT** through the USDT/BUSD 0.01% pool, pushing the pool's tick from
   **2 → 29,796** (BUSD made artificially cheap vs. USDT).
3. **Calls `StakedV3.Invest(2, 1e18, 2, 1, 7, deadline)`** with a token already deposited. Because
   pool `id = 2` has `isFarm = true`, `Invest` runs the full Farm-management path: it
   `harvest`s, `decreaseLiquidity`s (pulling the protocol's real liquidity out of the pool **at the
   manipulated price** — receiving 0 USDT + 37,853 BUSD), then performs an
   **unprotected internal `Swap`** (36,128 BUSD for only 1,627 USDT) **and re-`Mint`** into a tick range computed from the manipulated
   `slot0`, locking the protocol's funds into a mispriced position.
4. **Reverses the manipulation** — swaps the 11.82M USDT back to BUSD, restoring the pool and walking
   away with **more BUSD than it injected**.

Because all positioning is done with flash-loaned capital that is repaid in the same transaction, the
attacker's only net change is the **30,473.19 BUSD** drained from the protocol's mispriced LP — roughly
$31K.

---

## Background — what StakedV3 does

`StakedV3` ([source](sources/StakedV3_b8dc09/_StakedV3_extracted.sol)) lets a user deposit a *single*
token into a "project" (`pool` struct, indexed by `id`). For projects flagged `isFarm[id] = true`, the
contract automatically converts the deposit into a two-sided PancakeSwap V3 concentrated-liquidity
position and stakes the position NFT into a MasterChefV3 farm. The audited project here is `id = 2`,
a **USDT/BUSD** pair on the 0.01% (`fee = 100`) V3 pool.

The relevant moving parts:

- **`Invest`** ([:450-511](sources/StakedV3_b8dc09/_StakedV3_extracted.sol#L450-L511)) — the deposit
  entry point. For a farmed project it harvests, optionally rebalances, swaps one token into the other
  per `lpRate`, and mints/appends liquidity.
- **`Challenge`** ([:709-750](sources/StakedV3_b8dc09/_StakedV3_extracted.sol#L709-L750)) — reads the
  pool's **current** `slot0()` price and the position's tick range, then asks `Compute` how much of each
  token the position currently represents. The result drives every downstream decision.
- **`Swap` → `_swap`** ([:806-884](sources/StakedV3_b8dc09/_StakedV3_extracted.sol#L806-L884)) — the
  internal router wrapper that actually trades the protocol's tokens.
- **`MintTick` / `Mint`** ([:590-707](sources/StakedV3_b8dc09/_StakedV3_extracted.sol#L590-L707)) —
  recomputes a tick range from the **current** `slot0` and mints a fresh position.

The on-chain pool parameters at the fork block (from the trace):

| Parameter | Value |
|---|---|
| V3 pool | `0x4f3126…9818` (USDT/BUSD, fee 100 = 0.01%) |
| StakedV3 farm position `tokenId` | `138703` |
| Position tick range | `[-17, 17]` (tight, near 1:1 — appropriate for a stable pair) |
| Pool tick **before** attack | 2 |
| Pool tick **after** manipulation | **29,796** (`slot0` returns `3.514e29, 29796, …`, [:2149](output.txt)) |
| Pool tick after StakedV3's own swap | 32,209 (`3.965e29, 32209, …`, [:2468](output.txt)) |
| Protocol position liquidity removed | `22,267,725,135,386,876,207,004,445` (≈2.23e25) |

The position lives in the `[-17, 17]` tick band — i.e. it only holds two-sided liquidity while the
pool price is within ~0.17% of 1:1. The attacker's job is to shove the pool price *far outside* that
band before forcing the protocol to act on it.

---

## The vulnerable code

### 1. Pricing is read live from the spot pool

`Challenge` and `MintTick` both read `IUniswapV3Pool(pool).slot0()` — the **instantaneous** pool price —
with no TWAP and no sanity check:

```solidity
// Challenge() — sources/StakedV3_b8dc09/_StakedV3_extracted.sol#L726
(sqrtPriceX96,,,,,,) = IUniswapV3Pool(pools[id].pool).slot0();
...
(amount0,amount1) = ICompute(compute).getAmountsForLiquidity(
    sqrtPriceX96, sqrtRatioAX96, sqrtRatioBX96, tokenPosition.liquidity);
```

Whatever the spot price is *at call time* is taken as ground truth for how much each token the
position represents — and that number then decides how much liquidity is removed and how the
protocol rebalances.

### 2. The internal swap has no real slippage guard

Inside `Invest`, the protocol swaps the deposit token into the paired token via
[`Swap`](sources/StakedV3_b8dc09/_StakedV3_extracted.sol#L806-L826):

```solidity
function Swap(uint id, address tokenIn, address tokenOut,
             uint inAmount, uint outAmount, uint side) private returns (uint,uint) {
    bytes memory path;
    if(side == 0) {
        path = abi.encodePacked(tokenIn, pools[id].fee, tokenOut);
        outAmount = pointHandle(pools[id].point, outAmount, false); // ← "min out" = quote * (1 - point)
    } ...
    if(inAmount > 0 && outAmount > 0) {
        _swap(tokenIn, inAmount, outAmount, path, side);
    }
}
```

`outAmount` (the eventual `amountOutMinimum`) is derived from `quoteAmount`, and inside `Invest` that
value is **whatever the caller passed in** when the rebalance branch is *not* taken:

```solidity
// Invest() — sources/StakedV3_b8dc09/_StakedV3_extracted.sol#L489-L493
if(!pass) {
    (quoteAmount,) = _amountOut(id, pools[id].token0, pools[id].token1, amount0, false);
}
// Exchange token0 -> token1: spend a fixed number of tokens
Swap(id, pools[id].token0, pools[id].token1, amount0, quoteAmount, 0);
```

The attacker calls `Invest(2, 1e18, /*quoteAmount=*/2, 1, 7, deadline)`. Either:
- the rebalance branch *is* taken and `quoteAmount` is re-derived from `QuoterV2` at the **manipulated**
  price (so the "minimum" already reflects the bad price), or
- it is not taken and the attacker's `quoteAmount = 2` (essentially zero) is used directly.

Either way, `amountOutMinimum` provides **no protection against the attacker's own manipulation** — it
is either attacker-supplied or computed from the very price the attacker just moved.

### 3. Liquidity is removed and re-minted at the manipulated price

`Invest` → `decreaseLiquidity` pulls the protocol's real position out of the pool using mins derived
from the manipulated `Challenge` amounts ([`_remove`, :561-588](sources/StakedV3_b8dc09/_StakedV3_extracted.sol#L561-L588)),
then `Mint` ([:621-659](sources/StakedV3_b8dc09/_StakedV3_extracted.sol#L621-L659)) recomputes a brand-new
tick band from the **manipulated** `slot0` and re-mints. The protocol's capital is thus parked into a
position that is correct *only* at the fake price; when the attacker reverts the price, that position is
left holding the wrong token mix and the difference is the attacker's profit.

---

## Root cause — why it was possible

A PancakeSwap V3 pool's `slot0()` price is a **manipulable spot oracle**: a single large swap moves it
arbitrarily within one transaction, and a flash loan supplies the capital for free. `StakedV3` trusts
that spot price in three compounding ways:

1. **Spot price as truth.** `Challenge`/`MintTick` read `slot0()` with no TWAP, no deviation bound, and
   no external oracle cross-check. The amount of liquidity to remove, the swap size, and the new tick
   band are all functions of a number the attacker controls.
2. **No protocol-enforced slippage.** The internal `Swap` uses an `amountOutMinimum` that is either the
   **caller's `quoteAmount`** or a quote taken at the manipulated price. A protocol that swaps its *own*
   user funds must price the trade against an independent reference; here it never does.
3. **Permissionless, parameter-driven trigger.** `Invest` is public and `nonReentrant`-guarded but not
   access-controlled, and the attacker supplies `id`, `quoteAmount`, etc. So the attacker chooses
   *exactly when* the reserve-removing rebalance happens — i.e. immediately after manipulating the pool.

The composition is the classic flash-loan price-manipulation pattern: *cheaply move a spot price → make
the victim transact at that price → move the price back*. The victim is not a lending protocol reading a
price feed, but an LP-management contract reading its own pool — the same flaw with extra steps.

---

## Preconditions

- A funded, farmed project exists (`pools[2].inStatus == true`, `isFarm[2] == true`) holding a real V3
  position with meaningful liquidity (tokenId `138703`, ~2.23e25 liquidity in the `[-17,17]` band).
- The attacker can deposit at least a dust amount of `token0` (1 BUSD here) to enter `Invest`.
- Working capital in BUSD to move the USDT/BUSD pool far outside the position's tick band. The attack
  borrows **~13.25M BUSD** across three flash sources and repays all of it in-tx, so it is fully
  **flash-loanable** — net attacker capital required is ~0.
- A V3 pool whose `slot0` spot price can be moved cheaply (the 0.01% USDT/BUSD pool, despite deep
  liquidity, is moved several thousand ticks by a 12M BUSD swap).

---

## Attack walkthrough (with on-chain numbers from the trace)

All figures are taken directly from the `Swap` / `Flash` / `DecreaseLiquidity` / `Mint` events in
[output.txt](output.txt). The exploit is one transaction; the three flash loans are nested and repaid
on the way out.

| # | Step | Trace evidence | Effect |
|---|------|----------------|--------|
| 0 | **Flash-borrow BUSD** from Pair1, Pair2, Pair3 | `Pair1::flash(…, 7,462,966.93 BUSD)` ([:1612](output.txt)), `Pair2::flash(…, 1,634,658.63 BUSD)` ([:1630](output.txt)), `Pair3::flash(…, 4,155,077.68 BUSD)` ([:1646](output.txt)) | ≈ **13.25M BUSD** in hand. |
| 1 | **Manipulate** — swap **12,000,000 BUSD → 11,822,760.36 USDT** through the V3 pool | `emit Swap(... amount1: 12,000,000 BUSD in, amount0: -11,822,760.36 USDT out, tick: 29796)` ([:1998](output.txt)) | Pool price driven so BUSD is cheap vs USDT; tick jumps from 2 to 29,796. |
| 2 | **Trigger** — `StakedV3.Invest(2, 1e18, 2, 1, 7, deadline)` | `StakedV3::Invest(2, 1e18, 2, 1, 7, …)` ([:2133](output.txt)); pulls 1 BUSD via `transferFrom` ([:2134](output.txt)) | Enters the farmed-project rebalance path. |
| 3 | **Protocol withdraws at fake price** — `harvest` + `decreaseLiquidity` removes the whole position | `decreaseLiquidity(... liquidity: 2.226e25 ...) → (0, 37,853.24 BUSD)` ([:2182-2196](output.txt)) | Position liquidated, all of it in BUSD (the pool's token1); `Challenge()` had read **tick 29,796** ([:2149](output.txt)). |
| 4 | **Protocol mis-swaps & re-mints** — `Swap` 36,128.60 BUSD → 1,627.17 USDT, then `Mint` into a manipulated `[31887, 32531]` band | `Router::exactInput(... amountIn: 36,128.60 BUSD, amountOutMinimum: 1,610.90 ...)` ([:2430](output.txt)); `emit Mint(... tickLower: 31887, tickUpper: 32531, amount0: 83.53 USDT, amount1: 2,097.11 BUSD)` ([:2523](output.txt)) | This is where the value is lost. The swap also pushes the tick to 32,209. Protocol's capital re-parked into a position correct *only* at the fake price. |
| 5 | **Reverse manipulation** — swap **11,822,760.37 USDT → 12,034,115.35 BUSD** back through the pool | `emit Swap(... amount0: 11,822,760.37 USDT in, amount1: -12,034,115.35 BUSD out, tick: 2)` ([:2889](output.txt)) | Pool price restored; attacker receives **more BUSD than the 12M it spent**. |
| 6 | **Repay all three flash loans** (principal + fee) | `Flash(... amount1: 4,155,077.68, paid1: 2,077.54)` ([:3037](output.txt)); `Flash(... 1,634,658.63, paid1: 817.33)` ([:3053](output.txt)); `Flash(... 7,462,966.93, paid1: 746.30)` ([:3071](output.txt)) | ~3,641 BUSD total in flash fees paid. |
| 7 | **Profit** | `Attacker BUSD balance after exploit: 30473.187…` ([:1569](output.txt) / [:3080](output.txt)) | **+30,473.19 BUSD** kept. |

### Why the protocol bleeds value

In step 3 the protocol removes its `[-17, 17]` position while the pool is at tick 29,796 — thousands of
ticks *above* its range — so the position reads as essentially **single-sided** (all BUSD, per
`getAmountsForLiquidity` at the fake price). The protocol then sells 36,128.60 of that BUSD for only
1,627.17 USDT, although the two are worth about the same, and re-mints into a tick band built
around the fake price (`[31887, 32531]`, step 4). When the attacker swaps the pool back to ~tick 2
(step 5), that freshly-minted position is now badly out of range and worth far less than the capital the
protocol put in. The lost LP value flows to the attacker as the favorable leg of its round-trip swap:
12,034,115.35 BUSD received vs. 12,000,000 BUSD spent on manipulation, minus flash fees, nets the
**30,473.19 BUSD** profit.

### Profit accounting (BUSD)

| Direction | Amount |
|---|---:|
| Out — manipulation swap (BUSD → USDT) | 12,000,000.00 |
| In — reverse swap (USDT → BUSD) | 12,034,115.35 |
| Out — flash fee, Pair3 | 2,077.54 |
| Out — flash fee, Pair2 | 817.33 |
| Out — flash fee, Pair1 | 746.30 |
| Out — deposit into Invest | 1.00 |
| **Net retained** | **≈ 30,473.19** |

The trace's final `Attacker BUSD balance after exploit: 30473.187414485918927438` confirms the figure
to the wei.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker contract"
    participant F as "PancakeV3 pairs (flash)"
    participant R as "PancakeRouter"
    participant P as "USDT/BUSD V3 pool (0.01%)"
    participant S as "StakedV3"
    participant M as "MasterChefV3 farm"

    Note over P: "Honest price ~1:1<br/>StakedV3 position in tick [-17,17]"

    rect rgb(255,243,224)
    Note over A,F: "Step 0 — borrow ~13.25M BUSD"
    A->>F: "flash() x3 (Pair1/2/3)"
    F-->>A: "7.46M + 1.63M + 4.16M BUSD"
    end

    rect rgb(255,235,238)
    Note over A,P: "Step 1 — manipulate spot price"
    A->>R: "exactInput 12,000,000 BUSD -> USDT"
    R->>P: "swap()"
    P-->>A: "11,822,760 USDT (tick -> 29,796)"
    end

    rect rgb(227,242,253)
    Note over A,S: "Step 2-4 — force the victim to act at the fake price"
    A->>S: "Invest(2, 1e18, quoteAmount=2, ...)"
    S->>M: "harvest + decreaseLiquidity (reads slot0)"
    M-->>S: "position removed as ~single-sided BUSD (37,853)"
    S->>R: "Swap 36,128 BUSD -> 1,627 USDT (amountOutMin from manipulated quote)"
    S->>M: "Mint new position in band [31887, 32531]"
    Note over S: "protocol capital parked at fake price"
    end

    rect rgb(243,229,245)
    Note over A,P: "Step 5 — reverse the manipulation"
    A->>R: "exactInput 11,822,760 USDT -> BUSD"
    R->>P: "swap()"
    P-->>A: "12,034,115 BUSD (tick -> 2)"
    end

    rect rgb(232,245,233)
    Note over A,F: "Step 6 — repay flash loans"
    A->>F: "repay principal + ~3,641 BUSD fees"
    end

    Note over A: "Net +30,473.19 BUSD (the victim's leaked LP value)"
```

### Pool / position state evolution

```mermaid
flowchart TD
    S0["Stage 0 - Honest<br/>pool tick ~1:1<br/>StakedV3 position in [-17,17]"]
    S1["Stage 1 - After manipulation swap<br/>12M BUSD in, 11.82M USDT out<br/>pool tick 29,796"]
    S2["Stage 2 - Invest withdraws<br/>decreaseLiquidity reads slot0 at fake price<br/>position read as ~single-sided BUSD"]
    S3["Stage 3 - Protocol re-mints<br/>Swap 36,128 BUSD to 1,627 USDT (no real slippage cap)<br/>pool tick 32,209<br/>new position in band [31887, 32531]"]
    S4["Stage 4 - Reverse swap<br/>11.82M USDT in, 12.03M BUSD out<br/>pool tick ~2 (restored)"]
    S5["Stage 5 - Settlement<br/>repay flash loans + fees<br/>attacker keeps 30,473.19 BUSD"]

    S0 -->|"buy USDT with 12M BUSD"| S1
    S1 -->|"call Invest(2, ...)"| S2
    S2 -->|"unprotected internal Swap + Mint"| S3
    S3 -->|"sell 11.82M USDT back"| S4
    S4 -->|"repay 3 flash loans"| S5

    style S1 fill:#ffe0b2,stroke:#ef6c00
    style S3 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S5 fill:#c8e6c9,stroke:#2e7d32
```

### The flaw inside `Invest` / `Swap`

```mermaid
flowchart TD
    Start(["Invest(id, amount, quoteAmount, ...) - PUBLIC"]) --> Farm{"isFarm[id] ?"}
    Farm -- no --> Skip["plain accounting, no swap"]
    Farm -- yes --> Chal["Challenge(id): read slot0() spot price"]
    Chal --> Pass{"position still two-sided ?<br/>(pass = amount0 and amount1 > 0)"}
    Pass -- "no (price moved out of band)" --> Reb["harvest + decreaseLiquidity + reSwap + withdraw<br/>(all at manipulated price)"]
    Reb --> Quote["quoteAmount = QuoterV2 at MANIPULATED price"]
    Pass -- yes --> KeepQuote["quoteAmount = caller-supplied value (e.g. 2)"]
    Quote --> Sw["Swap(token0, token1, amount0, quoteAmount, 0)"]
    KeepQuote --> Sw
    Sw --> Min["amountOutMinimum = pointHandle(point, quoteAmount, false)<br/>= attacker-influenced 'minimum'"]
    Min --> Exec["_swap -> Router.exactInput()"]
    Exec --> Mint["Mint(): new tick band from MANIPULATED slot0"]
    Mint --> Broken(["Protocol capital parked at fake price;<br/>value leaks when price is restored"])

    style Min fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Broken fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Chal fill:#fff3e0,stroke:#ef6c00
```

---

## Remediation

1. **Do not price internal swaps off the spot pool.** Replace `slot0()`-derived sizing with a manipulation-
   resistant reference: a Uniswap/Pancake V3 **TWAP** (`observe()`), a Chainlink feed, or both with a
   deviation bound. The protocol must value its own funds against a price the caller cannot move in-tx.
2. **Enforce protocol-owned slippage.** `amountOutMinimum` / `amountInMaximum` for any swap of *protocol*
   funds must be computed by the contract from a trusted price and a small bounded slippage — never taken
   from the caller's `quoteAmount`, and never from a quote sampled at the just-moved spot price.
3. **Bound rebalance/withdraw on price deviation.** Before `decreaseLiquidity` + re-`Mint`, require that the
   live `slot0` price is within a tight band of the TWAP; revert otherwise. This makes the
   "withdraw-at-fake-price → re-mint-at-fake-price" sequence unreachable during manipulation.
4. **Sanity-check `Challenge` output.** If a tight stable-pair position (`[-17,17]`) reads as fully
   single-sided, that is a red flag for an out-of-range / manipulated price — treat it as a revert
   condition rather than a normal rebalance.
5. **Gate or rate-limit `Invest`'s rebalance path.** A permissionless function that liquidates and re-mints
   the entire protocol position on demand lets an attacker choose the moment of maximum manipulation.
   Restrict heavy rebalancing to a keeper/role, or make it a no-op when the pool price is anomalous.

---

## Fix

**Check the pool's spot price against its TWAP before every internal swap.** `Swap()` now calls
a new private view, `checkPrice(id)`, before it hands any of the contract's tokens to the
router. `checkPrice` reads the pool's 30-minute TWAP tick with `observe()` and reverts with
`Staked::price deviates from TWAP` when the spot tick is further from it than the project's own
slippage setting allows (`point / pointMax`, 1% = 100 ticks for this project). Nothing else
changes: no storage, no constructor, no external function; the only other additions are the
`TWAP_PERIOD` constant and a one-function `IPoolObserve` interface.

```diff
 		if(inAmount > 0 && outAmount > 0) {
+			checkPrice(id); // FIX: never trade protocol funds at a spot price moved away from the TWAP
 			_swap(tokenIn,inAmount,outAmount,path,side);
 		}
 		return (inAmount,outAmount);
 	}
+
+	// FIX: window of the pool's own price oracle used as the reference price
+	uint32 private constant TWAP_PERIOD = 1800;
+
+	// FIX: revert if the pool's spot tick is further from its TWAP tick than the project's
+	// slippage setting allows (point / pointMax, 1 tick = 0.01%). A price pushed inside the
+	// current block (flash loan) is not in the TWAP, so protocol funds can no longer be swapped
+	// at a price (and a quote-based minimum) the caller has just moved.
+	function checkPrice(
+		uint id
+	) private view {
+		(,int24 tick,,,,,) = IUniswapV3Pool(pools[id].pool).slot0();
+		uint32[] memory secondsAgos = new uint32[](2);
+		secondsAgos[0] = TWAP_PERIOD;
+		(int56[] memory tickCumulatives,) = IPoolObserve(pools[id].pool).observe(secondsAgos);
+		int twapTick = int(tickCumulatives[1] - tickCumulatives[0]) / int(uint(TWAP_PERIOD));
+		int maxDeviation = (pools[id].point * 10000 / pointMax).toInt256();
+		require(abs(int(tick) - twapTick) <= maxDeviation,"Staked::price deviates from TWAP");
+	}
```

```diff
+
+// FIX: the pool's TWAP oracle (not part of the IUniswapV3Pool interface imported above)
+interface IPoolObserve {
+	function observe(uint32[] calldata secondsAgos) external view returns (int56[] memory tickCumulatives, uint160[] memory secondsPerLiquidityCumulativeX128s);
+}
```

**Why it stops the exploit.** The value leaves StakedV3 in the internal swap of `Invest()`:
with the pool pushed from tick 2 to 29,796, the contract sells ~36,128 BUSD for ~1,627 USDT, and
the swap's `amountOutMinimum` is a QuoterV2 quote taken at that same manipulated price, so it
accepts the trade. With the fix the swap first compares the spot tick (29,796) with the pool's
30-minute TWAP tick (2: a swap made earlier in the same block is not yet in the oracle). The
gap is far beyond 100 ticks, so `Invest()` reverts and takes the attacker's flash-loan callback,
the manipulation swap and all three flash loans with it. StakedV3 keeps its position
(tokenId 138703, liquidity 22,267,725,135,386,876,207,004,445) and the attacker gains nothing.
The check sits in `Swap()`, so it also covers the same rebalance-and-swap paths reachable
through `Extract()` and the owner's `Reboot()`. Honest deposits at normal prices still swap:
the spot tick stays within 100 ticks of the TWAP.

**Provenance.** NewFi published no post-mortem, fix commit or patched redeploy that we could
find; DeFiHackLabs files the incident as "Lack Slippage Protection" and links only Phalcon's
alert. This fix is ours: it gives every internal swap an independent reference price (the pool's
own TWAP oracle) and reuses the project's existing slippage setting as the allowed deviation,
which is the intent of Remediation items 1 to 3 above.

**Verified with Foundry.** The patched source ([patch/src/StakedV3.sol](patch/src/StakedV3.sol))
is compiled with the on-chain contract's exact compiler settings and etched over the live
`StakedV3` at the fork block ([patch/runtime/](patch/runtime/0xb8dc09eec82cab2e86c7edc8dd5882dd92d22411.hex)).
[test/NewFi_patch.sol](test/NewFi_patch.sol) runs the same attack against both versions. The
fork snapshot lacks the pool's TWAP observation slots (the original run never reads them), so
the test and the Playground set those 26 slots to their real values at block 30,043,573, read
from a BSC archive node; the functionality test likewise restores MasterChefV3's real token
approvals to the position manager.

```bash
_shared/run_poc.sh 2023-07-NewFi_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitProfits` (control, original code) | PASS: attacker nets 30,473.18 BUSD; StakedV3's position 138703 is removed and re-minted as 182823 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `Staked::price deviates from TWAP` (TWAP tick 2); attacker 0 BUSD; position 138703 and its liquidity unchanged; StakedV3's BUSD and USDT balances unchanged |
| `test_patched_investAtFairPriceStillWorks` (deposits still work) | PASS: at tick 2 a 1,000 BUSD `Invest()` swaps 638.57 BUSD through the TWAP check, books 1,000 BUSD for the user and raises the position's liquidity |
| `testExploit` (the original PoC, unchanged) | PASS: 30,473.19 BUSD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the `require` in `checkPrice()`
that refuses the internal swap.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has several
unrelated PoCs that fail to compile under `forge test`'s whole-project build):

```bash
_shared/run_poc.sh 2023-07-NewFi_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required ([test/NewFi_exp.sol:40](test/NewFi_exp.sol#L40) forks at
  block `30,043,573`). The `bsc` alias in `foundry.toml` must point at an archive node that serves
  historical state; pruned public RPCs fail with `header not found` / `missing trie node`.
- The exploit logic lives in
  [`pancakeV3FlashCallback`](test/NewFi_exp.sol#L61-L77): three nested `flash()` calls accumulate BUSD,
  `BUSDToUSDT()` manipulates the price (12M BUSD), `StakedV3.Invest(2, 1 ether, 2, 1, 7, …)` triggers the
  victim, then `USDTToBUSD()` reverses it.

Expected tail:

```
  Attacker BUSD balance after exploit: 30473.187414485918927438

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 157.90s
Ran 1 test suite in 168.88s: 1 tests passed, 0 failed, 0 skipped (1 total tests)
```

---

*Reference: DeFiHackLabs — NewFi/StakedV3, BSC, ~$31K. Attacker analysis thread: https://twitter.com/Phalcon_xyz/status/1680961588323557376*

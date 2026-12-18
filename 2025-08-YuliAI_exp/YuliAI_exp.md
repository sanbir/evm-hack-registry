# YuliAI Exploit — Buyback Priced off a Flash-Manipulated V3 Spot Price

> **Vulnerability classes:** vuln/oracle/spot-price · vuln/oracle/price-manipulation · vuln/governance/flash-loan-attack

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many
> unrelated PoCs that do not whole-compile under `forge test`, so this one was
> extracted). Full verbose trace: [output.txt](output.txt).
> The vulnerable buyback contract is **unverified** on BscScan; its behaviour is
> reconstructed below directly from the on-chain execution trace. Supporting
> verified sources that were downloaded: the
> [YULIAI token](sources/YuliAIToken_DF54ee/contracts_YULIAI.sol) and the
> [Moolah flash-loan pool](sources/Moolah_75C42E/src_moolah_Moolah.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~**$78,800** — 78,799.93 USDT drained from the YULIAI buyback contract |
| **Vulnerable contract** | YULIAI buyback / `sellToken` — [`0x8262325Bf1d8c3bE83EB99f5a74b8458Ebb96282`](https://bscscan.com/address/0x8262325Bf1d8c3bE83EB99f5a74b8458Ebb96282) (**unverified**) |
| **Priced-off pool** | YULIAI/USDT PancakeSwap V3 0.5% pair `0xa687C7B3c2Cf6AdAEF0c4eDAB234c55b88e01333` (fee tier `10000`) |
| **Quoter abused** | PancakeSwap `QuoterV2` `0xB048Bbc1Ee6b733FFfCFb9e9CeF7375518e25997` |
| **Token** | `YULIAI` (vanilla OZ ERC20) — [`0xDF54ee636a308E8Eb89a69B6893efa3183C2c1B5`](https://bscscan.com/address/0xDF54ee636a308E8Eb89a69B6893efa3183C2c1B5#code) |
| **Flash-loan source** | Moolah (Morpho-fork, **0-fee**) `0x8F73b65B4caAf64FBA2aF91cC5D4a2A1318E5D8C` |
| **Attacker EOA** | [`0x26f8bf8a772b8283bc1ef657d690c19e545ccc0d`](https://bscscan.com/address/0x26f8bf8a772b8283bc1ef657d690c19e545ccc0d) |
| **Attacker contract** | [`0xd6b9ee63c1c360d1ea3e4d15170d20638115ffaa`](https://bscscan.com/address/0xd6b9ee63c1c360d1ea3e4d15170d20638115ffaa) |
| **Attack tx** | [`0xeab946cfea49b240284d3baef24a4071313d76c39de2ee9ab00d957896a6c1c4`](https://bscscan.com/tx/0xeab946cfea49b240284d3baef24a4071313d76c39de2ee9ab00d957896a6c1c4) |
| **Chain / block / date** | BSC / fork at 57,432,055 (attack at 57,432,056) / 2025-08-13 |
| **Compiler (token)** | Solidity v0.8.22 (OZ Contracts ^5.0.0) |
| **Bug class** | Spot-price oracle manipulation — buyback prices a token off a single-block DEX spot price |

---

## TL;DR

The contract at `0x8262…6282` is a **YULIAI buyback desk**: anyone can call `sellToken(amount)`
to sell YULIAI to it, and it pays out **USDT computed from the live YULIAI/USDT PancakeSwap V3 spot
price** (it calls `QuoterV2.quoteExactInputSingle(YULIAI → USDT)` and pays out ~95% of the quote,
keeping a 5% fee). It holds a working float of USDT to settle these buybacks.

Because the price comes straight from the **instantaneous V3 spot price of a low-liquidity pool**,
an attacker can pump that price within a single transaction and then sell into the buyback at the
inflated rate. The attacker:

1. Flash-borrows **200,000 USDT** from Moolah (0 fee).
2. Buys YULIAI in the V3 pool with all 200k USDT — this pushes the spot price from **0.003523
   USDT/YULIAI to 0.030416 USDT/YULIAI (~8.6×)** and gives the attacker **19,127,762 YULIAI**.
3. Calls `sellToken(95,638 YULIAI)` **35 times in a loop**. Each call re-quotes the (still-inflated)
   spot price — `QuoterV2` is a *static simulation* that reverts internally, so it **does not move the
   real pool**, and every iteration is quoted at the same fat price (~2,852 USDT gross, **2,709.89
   USDT net** to the attacker). The 36th call reverts with `BEP20: transfer amount exceeds balance`
   because the buyback's USDT float is exhausted — the attacker's `try/catch` simply breaks the loop.
4. Dumps the **remaining 15,780,403 YULIAI** back into the V3 pool for **183,953 USDT**.
5. Repays the 200k loan.

The buyback paid out **94,846 USDT** for YULIAI it then valued at the deflating pool price; combined
with the residual pool dump, the attacker walked away with **+78,799.93 USDT**, all of it the
buyback desk's float.

---

## Background — what the protocol does

`YULIAI` ([source](sources/YuliAIToken_DF54ee/contracts_YULIAI.sol)) is a completely ordinary OpenZeppelin
ERC20/`ERC20Burnable`/`Ownable` token with an 8,000,000,000 fixed supply — **there is no bug in the
token itself**:

```solidity
contract YuliAIToken is ERC20, ERC20Burnable, Ownable {
    constructor(address initialOwner) ERC20("YULI AI", "YULIAI") Ownable(initialOwner) {
        _mint(msg.sender, 8000000000 * 10 ** decimals());
    }
}
```
[contracts_YULIAI.sol:9-15](sources/YuliAIToken_DF54ee/contracts_YULIAI.sol#L9)

The vulnerable component is a **separate, unverified buyback contract** at `0x8262…6282`. From the
trace, every `sellToken{value: …}(tokenAmount)` call does the following, in order:

1. `QuoterV2.quoteExactInputSingle({ tokenIn: YULIAI, tokenOut: USDT, amountIn: tokenAmount, fee: 10000 })`
   — asks "how much USDT is `tokenAmount` YULIAI worth *right now* in the V3 pool?"
   ([output.txt:1641](output.txt)). The quote returned **2,852.515 USDT** for 95,638.81 YULIAI.
2. `YULIAI.transferFrom(seller → buyback, tokenAmount)` — pulls the YULIAI in
   ([output.txt:1678](output.txt)).
3. `USDT.transfer(feeRecipient 0x078F…8A9a, 142.626 USDT)` — a **5% fee**
   ([output.txt:1684](output.txt)).
4. `USDT.transfer(seller, 2,709.889 USDT)` — the remaining **95%** of the quote
   ([output.txt:1690](output.txt)).

So the buyback's entire pricing model is *"trust the current PancakeSwap V3 spot price of
YULIAI/USDT."* It also keeps a finite USDT inventory to settle sellers — that inventory is the prize.

Moolah ([source](sources/Moolah_75C42E/src_moolah_Moolah.sol)) is a Morpho-style lending market that
offers a **0-fee** flash loan, which the attacker used purely as free working capital:

```solidity
function flashLoan(address token, uint256 assets, bytes calldata data) external whenNotPaused {
    require(assets != 0, ErrorsLib.ZERO_ASSETS);
    emit EventsLib.FlashLoan(msg.sender, token, assets);
    IERC20(token).safeTransfer(msg.sender, assets);
    IMoolahFlashLoanCallback(msg.sender).onMoolahFlashLoan(assets, data);
    IERC20(token).safeTransferFrom(msg.sender, address(this), assets); // exactly `assets`, no premium
}
```
[Moolah.sol:571-581](sources/Moolah_75C42E/src_moolah_Moolah.sol#L571)

---

## The vulnerable code

The buyback at `0x8262…6282` is unverified, so there is no Solidity source to quote. Its logic is
unambiguous from the trace, however. Reconstructed, `sellToken` is equivalent to:

```solidity
// RECONSTRUCTED from the execution trace — contract 0x8262…6282 is unverified
function sellToken(uint256 tokenAmount) external payable {
    // (1) price the token off the *live* V3 spot price — THE BUG
    uint256 usdtOut = QUOTER.quoteExactInputSingle(
        QuoteExactInputSingleParams({
            tokenIn:  YULIAI,
            tokenOut: USDT,
            amountIn: tokenAmount,
            fee:      10000,
            sqrtPriceLimitX96: 0
        })
    );                                            // == 2,852.515 USDT in the attack

    // (2) take the seller's YULIAI
    IERC20(YULIAI).transferFrom(msg.sender, address(this), tokenAmount);

    // (3) 5% fee, (4) 95% to the seller, paid out of this contract's USDT float
    uint256 fee = usdtOut * 5 / 100;              // 142.626 USDT
    IERC20(USDT).transfer(feeRecipient, fee);
    IERC20(USDT).transfer(msg.sender, usdtOut - fee); // 2,709.889 USDT  <-- drains float
}
```

The single load-bearing line is `(1)`: the payout is a pure function of
`QuoterV2.quoteExactInputSingle(...)`, i.e. of the **current pool spot price**. There is no TWAP,
no slippage cap, no per-block rate limit, and no sanity bound on how much USDT a seller can extract.

`QuoterV2.quoteExactInputSingle` is a *view-style simulator*: it calls `pool.swap(...)` inside a
`try` and reverts the inner swap, decoding the would-be output from the revert data
([output.txt:1641-1677](output.txt)). It therefore reports the spot price **without ever changing the
pool**, which is exactly what lets the attacker quote the same inflated price 35 times in a row.

---

## Root cause — why it was possible

A constant-product (or concentrated-liquidity) DEX spot price is a *snapshot of two reserves at one
instant*. It can be moved arbitrarily far, in either direction, by a single large swap inside the same
transaction — and PancakeSwap V3 enforces no constraint that prevents that. Using such a number
as the **authoritative settlement price** for a contract that pays out real assets is the canonical
"spot-price oracle manipulation" bug.

The buyback compounds it in three ways:

1. **Spot price as oracle.** `sellToken` pays USDT proportional to `quoteExactInputSingle(YULIAI→USDT)`
   at block-current reserves. The attacker pre-pumped those reserves with a 200k-USDT buy, so the
   quote was ~8.6× the honest price.
2. **The quoter is non-mutating, so the inflated price is re-usable.** Because `QuoterV2` simulates and
   reverts, calling `sellToken` does **not** decay the spot price. The attacker harvested the *same*
   fat quote on every one of the 35 loop iterations until the buyback simply ran out of USDT.
3. **No payout cap / inventory guard.** The contract holds a finite USDT float and will keep paying
   until a `transfer` reverts on insufficient balance. There is no daily cap, no per-tx cap, and no
   check that the USDT it pays out is backed by anything other than YULIAI it acquired at an
   attacker-chosen price.

The flash loan (Moolah, 0 fee) made the whole thing capital-free: the 200k USDT used to pump the
price is borrowed and repaid within the same transaction, so the attacker risked nothing but gas.

---

## Preconditions

- The buyback prices off the **instantaneous** YULIAI/USDT V3 spot price (no TWAP/oracle). ✓
- The YULIAI/USDT V3 pool is **thin enough** that ~200k USDT moves the price several-fold (it moved it
  ~8.6×). ✓
- The buyback holds a **USDT float** larger than its per-call payout, so a loop can drain it
  (here ≈ 95k USDT, drained over 35 calls). ✓
- A source of capital to pump the price. Any flash loan suffices; the attacker used Moolah's
  **0-fee** USDT flash loan, so the attack is entirely capital-free and risk-free.

---

## Attack walkthrough (with on-chain numbers from the trace)

The V3 pool's `token0 = USDT` (`0x55d3…`), `token1 = YULIAI` (`0xDF54…`); the "price" below is
quoted as **USDT per YULIAI**, derived from the `sqrtPriceX96` in the pool `slot0`/`Swap` data.

| # | Step | YULIAI price (USDT/YULIAI) | Attacker YULIAI | Attacker USDT | Source |
|---|------|---------------------------:|----------------:|--------------:|--------|
| 0 | **Flash-borrow** 200,000 USDT from Moolah (0 fee) | 0.003523 (honest) | 0 | 200,000 | [output.txt:1588](output.txt) |
| 1 | **Pump**: swap 200,000 USDT → 19,127,762 YULIAI in V3 pool | **0.030416** (~8.6× up) | 19,127,762 | 0 | [output.txt:1603-1632](output.txt) |
| 2 | `sellToken(95,638)` ×35 — each quoted at 2,852.515 USDT gross, pays **2,709.889** net after 5% fee | ~0.0298 (quoter, non-mutating) | 15,780,403 left | **+94,846.13** | [output.txt:1640-3914](output.txt) |
| 3 | 36th `sellToken` reverts — buyback's USDT float exhausted → `catch break` | — | — | — | [output.txt:3966-3967](output.txt) |
| 4 | **Dump** remaining 15,780,403 YULIAI → 183,953.799 USDT back into V3 pool | 0.004558 (price falls) | 0 | +183,953.80 | [output.txt:3975-4031](output.txt) |
| 5 | **Repay** 200,000 USDT to Moolah | — | 0 | −200,000 | [output.txt:4014-4019](output.txt) |

Per-call detail of one `sellToken` (all 35 successful calls were identical to the wei):

| Item | Value |
|---|---:|
| YULIAI pulled from attacker | 95,638.810142 |
| Gross quote (`QuoterV2`) | 2,852.515277 USDT |
| Fee to `0x078F…8A9a` (5%) | 142.625764 USDT |
| **Net paid to attacker (95%)** | **2,709.889513 USDT** |

### Profit accounting (USDT)

| Direction | Amount |
|---|---:|
| In — 35 buyback payouts (35 × 2,709.889513) | +94,846.13 |
| In — final dump of 15.78M YULIAI to the pool | +183,953.80 |
| **Total in** | **+278,799.93** |
| Out — flash-loan repayment | −200,000.00 |
| **Net profit** | **+78,799.93** |

YULIAI conservation check (sanity): bought 19,127,762.03 = sold to buyback 3,347,358.35
(35 × 95,638.81) + dumped to pool 15,780,403.67. The attacker's measured USDT balance went from
**26.54 → 78,826.47** (net **+78,799.93**), matching the accounting to the wei.

The economic essence: the attacker spent **200,000 USDT** of (free) capital pumping the pool, then
extracted **94,846 USDT** from the buyback *plus* recovered **183,953 USDT** by selling the bulk of
its YULIAI back into the (still-elevated) pool. The pool round-trip alone (buy 200k → dump 183.9k)
was a **−16k loss** absorbed as the cost of price manipulation; the buyback's float more than paid
for it.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker contract
    participant M as Moolah (flash loan, 0-fee)
    participant V3 as YULIAI/USDT V3 pool
    participant Q as QuoterV2
    participant B as Buyback desk (0x8262…)

    A->>M: flashLoan(USDT, 200,000)
    M-->>A: 200,000 USDT

    rect rgb(255,243,224)
    Note over A,V3: Step 1 — pump the spot price
    A->>V3: exactInputSingle(200,000 USDT -> YULIAI)
    V3-->>A: 19,127,762 YULIAI
    Note over V3: price 0.003523 -> 0.030416 USDT/YULIAI (~8.6x)
    end

    rect rgb(255,235,238)
    Note over A,B: Step 2 — drain the buyback at the inflated quote (loop x35)
    loop 35 times
        A->>B: sellToken(95,638 YULIAI)
        B->>Q: quoteExactInputSingle(YULIAI -> USDT)
        Note over Q,V3: static SIMULATION (reverts internally)<br/>does NOT move the pool
        Q-->>B: 2,852.515 USDT (same every time)
        B->>A: pull 95,638 YULIAI
        B-->>A: pay 2,709.889 USDT (after 5% fee)
    end
    A->>B: sellToken(95,638) #36
    B--xA: revert "transfer amount exceeds balance" (float empty) -> catch break
    end

    rect rgb(232,245,233)
    Note over A,V3: Step 3 — dump leftover YULIAI, repay
    A->>V3: exactInputSingle(15,780,403 YULIAI -> USDT)
    V3-->>A: 183,953.80 USDT
    A->>M: repay 200,000 USDT
    end

    Note over A: Net +78,799.93 USDT (the buyback desk's float)
```

### Pool / buyback state evolution

```mermaid
flowchart TD
    S0["Stage 0 - Honest state<br/>V3 price 0.003523 USDT/YULIAI<br/>Buyback USDT float ~95k"]
    S1["Stage 1 - After 200k USDT pump<br/>V3 price 0.030416 USDT/YULIAI (~8.6x)<br/>Attacker holds 19,127,762 YULIAI"]
    S2["Stage 2 - Loop of 35 sellToken calls<br/>each quoted at the fat 0.0298 price<br/>+2,709.889 USDT per call (95% of quote)"]
    S3["Stage 3 - Buyback float drained<br/>36th sellToken reverts: 'transfer amount exceeds balance'<br/>+94,846 USDT total to attacker"]
    S4["Stage 4 - Dump 15.78M YULIAI to pool<br/>V3 price collapses to 0.004558<br/>+183,953 USDT recovered"]
    S5["Stage 5 - Repay 200k loan<br/>Net +78,799.93 USDT"]

    S0 -->|"flash-funded buy"| S1
    S1 -->|"sellToken x35 (non-mutating quote)"| S2
    S2 -->|"float exhausted"| S3
    S3 -->|"sell residual YULIAI"| S4
    S4 -->|"repay Moolah"| S5

    style S1 fill:#fff3e0,stroke:#ef6c00,stroke-width:2px
    style S3 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S5 fill:#c8e6c9,stroke:#2e7d32
```

### Why the loop works — the quote never decays

```mermaid
flowchart LR
    subgraph Real["Real pool state (unchanged during loop)"]
        P["sqrtPriceX96 fixed at the pumped level<br/>price ~0.0298 USDT/YULIAI"]
    end
    subgraph Sim["QuoterV2.quoteExactInputSingle"]
        Sw["pool.swap() inside a try{}"]
        Rv["inner swap REVERTS<br/>output decoded from revert data"]
        Sw --> Rv
    end
    P -->|"read reserves"| Sw
    Rv -->|"returns 2,852.515 USDT<br/>EVERY iteration"| Pay(["Buyback pays 2,709.889 USDT<br/>x35 until float empty"])

    style Rv fill:#fff3e0,stroke:#ef6c00,stroke-width:2px
    style Pay fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Remediation

1. **Never settle real payouts off an instantaneous DEX spot price.** Price the buyback off a
   manipulation-resistant source: a Chainlink/redundant oracle, or at minimum a sufficiently long
   PancakeSwap V3 **TWAP** (`observe`), not `quoteExactInputSingle` at the current tick. A TWAP cannot
   be moved meaningfully within one transaction/block.
2. **Add slippage and inventory guards.** Cap the USDT payable per transaction and per block, and
   require the seller's price to be within a tight band of a trusted reference price; reject if the
   spot price has deviated from the TWAP by more than X%.
3. **Reject flash-loan-window pricing.** Because the entire attack lives in one transaction, a same-block
   deviation check (spot vs TWAP) defeats it: if `|spot − twap| / twap > threshold`, revert.
4. **Bound exposure to pool depth.** A buyback that sources price from a thin pool should size its
   per-trade payout to a small fraction of that pool's liquidity, so a single pump cannot be harvested
   repeatedly before the price corrects.
5. **(Defense in depth) Make the quote path self-correcting.** Even a real (mutating) swap-based price
   would have decayed across the 35 iterations; using the static `QuoterV2` removed the only natural
   brake. If a swap-derived price must be used, derive it from an actual executed swap whose price
   impact feeds back into the next quote.

---

## Fix

**Refuse to settle at a spot price that is more than ~2% away from the pool's 30-minute TWAP.**
`sellToken()` and `buyToken()` each get one changed line: before pricing the trade with
`QuoterV2`, they call a new internal `_requireSpotNearTwap()`. It finds the YULIAI/USDT pool
(from `QuoterV2.deployer()` and the desk's own `ERC20Token`, `USDTAddress` and `feeRate`, as
PancakeSwap's `PoolAddress.computeAddress` does), reads the spot tick from `slot0()` and the
30-minute average tick from `observe()`, and reverts unless the two are within 200 ticks
(1.0001^200 ≈ 2%). The quote and the payout code are unchanged, no storage slot is added (the
new values are constants), and no external function changes.

```diff
-        // token -> u
+        _requireSpotNearTwap(); // token -> u, only at a price close to the pool's TWAP
         uint256 tokenUSDTAmount = getPairPrice(
...
-        // u -> token
+        _requireSpotNearTwap(); // u -> token, only at a price close to the pool's TWAP
         uint256 tokenAmount = getPairPrice(
...
+    /* ========== PRICE GUARD ========== */
+    // The quoter prices at the pool's spot price, which one large swap moves within the
+    // same transaction. Settle only when the spot tick is within MAX_TICK_DEVIATION
+    // (~2%) of the pool's TWAP_WINDOW time-weighted average tick.
+    uint32 internal constant TWAP_WINDOW = 30 minutes;
+    int56 internal constant MAX_TICK_DEVIATION = 200; // 1.0001^200 = ~2.02%
+    bytes32 internal constant POOL_INIT_CODE_HASH = 0x6ce8eb472fa82df5469c6ab6d485f17c3ad13c8cd7af59b3d4a8026c5ce0f7e2;
+
+    function _requireSpotNearTwap() internal view {
+        (address token0, address token1) = ERC20Token < USDTAddress ? (ERC20Token, USDTAddress) : (USDTAddress, ERC20Token);
+        IPancakeV3PoolOracle pool = IPancakeV3PoolOracle(address(uint160(uint256(keccak256(abi.encodePacked(
+            hex"ff", IQuoterV2Deployer(quoterV2Address).deployer(), keccak256(abi.encode(token0, token1, feeRate)), POOL_INIT_CODE_HASH
+        ))))));
+        (, int24 spotTick, , , , , ) = pool.slot0();
+        uint32[] memory secondsAgos = new uint32[](2);
+        secondsAgos[0] = TWAP_WINDOW;
+        (int56[] memory tickCumulatives, ) = pool.observe(secondsAgos); // reverts "OLD" without TWAP_WINDOW of history
+        int56 deviation = int56(spotTick) - (tickCumulatives[1] - tickCumulatives[0]) / int56(uint56(TWAP_WINDOW));
+        require(deviation <= MAX_TICK_DEVIATION && deviation >= -MAX_TICK_DEVIATION, "Spot price deviates from TWAP");
+    }
```

(plus two small interfaces, `IQuoterV2Deployer` and `IPancakeV3PoolOracle`, after the contract;
full diff in [patch/fix.diff](patch/fix.diff)).

**Why it stops the exploit.** The attack's 200,000 USDT buy moves the pool from tick 56,487 to
34,929, about 21,500 ticks (the ~8.6× price jump), inside the same transaction, and every
`sellToken()` then priced off that tick. With the guard, no sale can settle at that price:

- In the fork state as it was, the pool keeps a single oracle observation (cardinality 1). The
  pump overwrites it with the current block, so `observe(1800)` has no 30-minute history and
  reverts `OLD`: the guard fails closed. Every `sellToken()` in the attack's loop reverts, its
  `try/catch` breaks out, it dumps its YULIAI back into the pool at a loss and cannot repay the
  200,000 USDT flash loan, so the whole transaction reverts. The desk keeps its 101,443.78 USDT
  float, the fee recipient gets nothing and the attacker gains 0, against +78,799.93 USDT on the
  original code (where the float ends at 1,605.75 USDT).
- With the pool's observation buffer grown (`increaseObservationCardinalityNext`, a permissionless
  pool call), `observe()` has a real 30-minute history and the deviation check itself rejects the
  pumped price: `sellToken()` reverts with `Spot price deviates from TWAP`, and the full attack
  reverts the same way.

**Growing the observation buffer is required, not optional.** With the pool's single
observation, `observe()` cannot average anything: when it works it extrapolates both cumulatives
from the current `slot0` tick, so the "TWAP" always equals the spot price and the deviation is
always 0. In that state the guard only means "no swap in this pool in the last 30 minutes". The
honest sale in the fork state passes only because the pool's last swap was about 2h12m before the
fork block. After **any** swap in the pool, including an ordinary 100 USDT buy, every
`sellToken()` and `buyToken()` reverts `OLD` for 30 minutes (tested on `sellToken()`, which reverts 5
minutes after the swap and settles 31 minutes after it; `buyToken()` runs the same guard first). So the fix works as a TWAP check, and keeps the desk usable,
only after `increaseObservationCardinalityNext` has grown the buffer enough that its oldest
observation is at least 30 minutes old under normal trading (at worst one slot per block that
contains a swap). With a grown buffer (64 slots in the test), 5 minutes after an ordinary swap the
30-minute TWAP tick is 56,483 against a spot tick of 56,468, and an honest sale settles at 95% of
the quote.

**Provenance.** Derived. No post-mortem or fixed redeploy was found: the PoC lists no
post-mortem, the only public report is the
[TenArmor alert](https://x.com/TenArmorAlert/status/1955817707808432584), and a search found no
statement from the project. The guard is Remediation items 1 and 3 above (price against a pool
TWAP; revert when the spot price deviates from it), built on the pool's own oracle so it needs no
new storage, constructor change or external price feed. It must be deployed together with a grown
pool observation buffer, as explained above. Two corrections to the sections above: the buyback has no
BscScan-verified source, but its source **is** verified on
[Sourcify](https://sourcify.dev/server/v2/contract/56/0x8262325Bf1d8c3bE83EB99f5a74b8458Ebb96282)
(`YULIAISWAPV2`, exact match), so the "reconstructed" `sellToken` above can be checked against
[patch/verified/contracts/YULIAI_SWAP_V2.sol](patch/verified/contracts/YULIAI_SWAP_V2.sol): the
pricing bug is as described, but the real function also takes a fixed `0.00025` BNB ticket
(`msg.value == ticketExchangeNFTPrice`), quotes at the owner-set `feeRate` (10,000 at the fork
block), sends the YULIAI to `receiver` and pays with `safeTransfer`, and it has a symmetric
`buyToken()` priced the same way, which the fix also guards. The desk's USDT float before the
attack was 101,443.78 USDT, not ≈95k (94,846.13 went to the attacker and 4,991.90 to the fee
recipient).

**Verified with Foundry.** The Sourcify source is kept in [patch/verified/](patch/verified/).
[patch/build-runtime.py](patch/build-runtime.py) recompiles it with solc 0.8.26, the optimizer at
1,000 runs and EVM `cancun`, and gets the on-chain runtime byte for byte apart from the metadata
hash (the contract has no immutables); it then compiles the patched
[patch/src/contracts/YULIAI_SWAP_V2.sol](patch/src/contracts/YULIAI_SWAP_V2.sol) into
[patch/runtime/0x8262325bf1d8c3be83eb99f5a74b8458ebb96282.hex](patch/runtime/0x8262325bf1d8c3be83eb99f5a74b8458ebb96282.hex),
which [test/YuliAI_patch.sol](test/YuliAI_patch.sol) etches over the desk at the fork block
before running the same attack.

```bash
python3 patch/build-runtime.py
_shared/run_poc.sh 2025-08-YuliAI_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_spotPriceDrainsBuyback` (control, original code) | PASS: attacker nets 78,799.932076881681340252 USDT; desk float 101,443.78 → 1,605.75 USDT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the attack reverts; desk keeps 101,443.78 USDT and its YULIAI, fee recipient and attacker unchanged; after the same pump, `sellToken()` reverts `OLD` |
| `test_patched_twapGuardRejectsPumpedPrice` (observation buffer grown) | PASS: the attack reverts; after the pump (tick 56,487 → 34,929) `sellToken()` reverts `Spot price deviates from TWAP` |
| `test_patched_honestSellAtSpotPrice` (functionality, buffer as deployed) | PASS: last pool swap ~2h12m earlier; selling the attack's 95,638.81 YULIAI without a pump pays 315.84 USDT, 95% of the unchanged quote (vs 2,709.89 at the pumped price) |
| `test_patched_honestBuyStillWorks` (functionality) | PASS: `buyToken(100 USDT)` delivers the quoted 28,074.90 YULIAI |
| `test_patched_cardinality1BlocksTradesForThirtyMinutesAfterAnySwap` (liveness, buffer as deployed) | PASS: after an ordinary 100 USDT swap, an honest `sellToken()` reverts `OLD` 5 minutes later; 31 minutes after the swap it settles (316.46 USDT, 95% of the quote) |
| `test_patched_grownBufferHonestSellAfterOrdinarySwap` (functionality, buffer grown to 64) | PASS: 5 minutes after an ordinary 100 USDT swap, TWAP tick 56,483 vs spot tick 56,468; an honest sale settles at 95% of the quote (316.46 USDT) |

The folder's two original `testExploit()` tests fail before and after this patch with
`CreateCollision`: the fork state already holds the recorded run's `AttackContract` at the test
contract's first `CREATE` address. The patch test deploys its copy of the attack with `CREATE2`.

The EVM Playground on this page has no **Patched** mode: its bundle has no source for the
buyback desk (it has no BscScan-verified source, which is what the Playground's source fetcher
uses), so the patch is verified with Foundry only.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail to whole-compile under `forge test`):

```bash
_shared/run_poc.sh 2025-08-YuliAI_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 57,432,055). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block; most public
  BSC RPCs prune it and fail with `header not found` / `missing trie node`.
- Local imports `../basetest.sol` and `../tokenhelper.sol` were copied into the project root next to
  the shared `interface.sol` so the relative imports resolve.
- Result: `[PASS] testExploit()` with the attacker's USDT balance going from **26.54 → 78,826.47**.

Expected tail:

```
Ran 1 test for test/YuliAI_exp.sol:YuliAI
[PASS] testExploit() (gas: 5208985)
Logs:
  Attacker Before exploit USDT Balance: 26.542161622221038197
  Attacker After exploit USDT Balance: 78826.474238503902378449

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 21.44s
```

---

*Reference: TenArmor alert — https://x.com/TenArmorAlert/status/1955817707808432584 (YuliAI, BSC, ~$78K).*

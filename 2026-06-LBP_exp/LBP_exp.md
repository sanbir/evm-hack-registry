# LBP (Little Boy Plus) Exploit — The Pool Itself Becomes a Miner and Is Paid Every Reward Since Launch

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/defi/reward-accounting · vuln/defi/pair-reserve-desync

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). The fork is served offline from a local anvil state
> (`anvil_state.json`), so no public RPC is needed.
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources: LBP token [src_LBP.sol](sources/LBP_88886f/src_LBP.sol)
> and its sibling [src_LBPHashrate.sol](sources/LBPHashrate_5E3cBc/src_LBPHashrate.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **610.56 BNB** total (≈ **592.41 BNB** to the profit receiver + **5 BNB** builder tip + gas/dust). Net asserted profit to `0x515788…`: **592.411358371332352817 BNB** |
| **Vulnerable contract** | `LBP` (Little Boy Plus) — [`0x88886f0fD371dfF856291bAdcEd45922bC888888`](https://bscscan.com/address/0x88886f0fD371dfF856291bAdcEd45922bC888888#code) and its mining sibling `LBPHashrate` — [`0x5E3cBc82D020be91a989Eb747934104E9AB585Fe`](https://bscscan.com/address/0x5E3cBc82D020be91a989Eb747934104E9AB585Fe) |
| **Victim pool** | LBP/USDT PancakeSwap V2 pair — [`0x00e3Ea08fD8CBaD955Ec5d2292Ad637670c31524`](https://bscscan.com/address/0x00e3Ea08fD8CBaD955Ec5d2292Ad637670c31524) |
| **Attacker EOA** | [`0xb26DFE6b6180A30e2A2D9826867cc7e06631825a`](https://bscscan.com/address/0xb26dfe6b6180a30e2a2d9826867cc7e06631825a) |
| **Attack contract** | coordinator `0x5449ded887576f43Fc339851e942eBc1E6F8118b` (deployed via `0x202bA7498C65F9F5C49b9c90953B562F9e0538FB`) |
| **Attack tx** | [`0x55856d9fda4c5be5193561c7d775e823c3d6e499da44aab9da963daf61c50b0c`](https://bscscan.com/tx/0x55856d9fda4c5be5193561c7d775e823c3d6e499da44aab9da963daf61c50b0c) |
| **Flash liquidity** | Moolah proxy `0x8F73b65B4caAf64FBA2aF91cC5D4a2A1318E5D8C` (USDT flash loan) + Pancake Vault `0x238a358808379702088667322f80aC48bAd5e6c4` (transient `lock`/`take`/`settle`) |
| **Chain / block / date** | BSC (chainId 56) / fork block **104,727,183** / June 2026 |
| **Compiler** | Solidity **v0.8.35+commit.47b9dedd**, optimizer **enabled, 1000 runs**, non-proxy (per `_meta.json`) |
| **Bug class** | The mining system credits the trading pair as a miner. The pair's reward start point was never set, so its first harvest pays for the whole history |

---

## TL;DR

LBP pays mining rewards to people who add liquidity to its trading pool. The attacker tricked it into recording the pool itself as a miner. The contract had never noted when the pool started mining, so it paid the pool rewards as if it had mined since launch. 115,092 new LBP appeared in the pool, and the attacker swapped them for the pool's USDT.

1. The attacker borrows about 41.9 million USDT in flash loans and buys LBP with 15,000,000 USDT.
2. They send LBP and USDT to the pair to add liquidity. Before finishing, they call `pair.skim(pair)`
   ([output.txt:2023](output.txt)). The pair sends its extra tokens to itself. LBP sees tokens arriving at the pair
   **from the pair**, and records the pair as the person adding liquidity.
3. `pair.mint()` gives the LP tokens to the attacker, but the mining credit goes to the recorded name: the pair gets
   **10,737,333 hLBP** ([output.txt:2098](output.txt)).
4. They call `hashrate.transferFrom(pair, DEAD, 0)`. Moving zero needs no permission, and it pays the pair's pending
   rewards. The pair's start point is still 0, so the contract mints **115,092 LBP** into the pair
   ([output.txt:2119-2121](output.txt)).
5. The pair treats tokens above its recorded reserve as a payment. The attacker calls `swap()` and receives
   **21,161,735 USDT** ([output.txt:2318-2332](output.txt)). They repay the loans and keep 592.41 BNB, after a 5 BNB tip to the block builder.

---

## Background — what LBP / LBPHashrate does

`LBP` ("Little Boy Plus", v8.0) is an immutable ERC-20 paired with USDT on
PancakeSwap V2. It bolts a "liquidity mining" economy onto the token. The mining
state machine is externalized into `LBPHashrate` (the "hLBP" sibling):

- **Hashrate = LP backing.** When a user adds LP to the LBP/USDT pair, LBP's
  `_update` hook detects the addLp pattern ("Method-B" staging, Layer 8c), and on
  the next pair op settles it via `hashrate.notifyCredit`, which mints the LP
  source an amount of *hashrate* equal to the USDT-equivalent value of their LP
  share ([src_LBPHashrate.sol#L342-L364](sources/LBPHashrate_5E3cBc/src_LBPHashrate.sol#L342-L364)).
- **Hashrate earns continuously-minted LBP.** A decaying emission curve advances
  two accumulators (`staticAccPerShare`, `nodeAccPerShare`). `_harvest(user)`
  pays `hash × (acc − userIndex) / 1e18` LBP via `lbp.mintReward`
  ([src_LBPHashrate.sol#L711-L746](sources/LBPHashrate_5E3cBc/src_LBPHashrate.sol#L711-L746)).
- **Each holder has a start point.** `userIndex[user]` stores the accumulator value at the holder's last payment, so
  they are paid only for the time since then. For an address that was never harvested, it is 0.
- **mintReward is the only emission path** and is cap-clamped to
  `MINING_MAX = TOTAL_SUPPLY − INITIAL_SUPPLY = 21,000,000 − 21,000 LBP`
  ([src_LBP.sol#L90-L95](sources/LBP_88886f/src_LBP.sol#L90-L95),
  [src_LBP.sol#L467-L492](sources/LBP_88886f/src_LBP.sol#L467-L492)).

On-chain parameters / pool state at the fork block (read directly from the trace):

| Parameter | Value | Source |
|---|---|---|
| LBP token position in pair | LBP is `token1`; USDT is `token0` (`reserve0 = USDT`, `reserve1 = LBP`) | [src_LBP.sol#L521-L526](sources/LBP_88886f/src_LBP.sol#L521-L526) |
| Initial pair reserves | USDT `439,363,604,173,946,711,436,972` (~439,363) / LBP `10,745,156,000,864,319,009,216` (~10,745) | [output.txt:1647](output.txt) |
| Pair LP totalSupply (initial) | `68,430,692,244,685,288,954,983` (~68,430) | [output.txt:1658](output.txt) |
| `tradingOpened` | `true` | [output.txt:1795](output.txt) |
| `factory.feeTo()` | `0x0ED943Ce24BaEBf257488771759F9BF482C39706` (non-zero ⇒ mint-fee on) | [output.txt:1781](output.txt) |
| Mining credit for an LP add | `hashAmount = 2 × lpDelta × currentRUsdt / currentTotalLp` | [src_LBPHashrate.sol#L355](sources/LBPHashrate_5E3cBc/src_LBPHashrate.sol#L355) |
| Moolah USDT liquidity (flash) | `7,772,960,679,833,989,887,601,242` (~7,772,960 USDT) | [output.txt:1622](output.txt) |
| Pancake Vault USDT (transient take) | `34,088,305,166,977,891,414,858,299` (~34,088,305 USDT) | [output.txt:1636](output.txt) |

---

## The vulnerable code

### 1. The pair can be recorded as the liquidity provider (the bug)

When LBP arrives at the pair together with USDT, the token assumes that someone is adding liquidity. It stores the
sender's address, to give them mining credit once the LP tokens exist:

```solidity
// _stagePending(...)
lastTransfer = from;          // ⚠️ `from` can be the pair itself
```
([_stagePending, L1004-L1006](sources/LBP_88886f/src_LBP.sol#L1004-L1006))

`pair.skim(pair)` makes the pair transfer its extra LBP to itself. Then `from == pair`, and the pair's address replaces
the attacker's. The code for the very first liquidity add does exclude the pair (`from != pair`). This later path
doesn't.

### 2. The pair's start point is never set

The token updates the reward start point of both sides on each transfer, but skips the pair:

```solidity
// Skip harvest when `from == pair` (buy / burn): pair holds no hashrate by
// construction.
if (from != pair) hashrate.notifyHarvest(from);
if (to != pair && to != from) {
    hashrate.notifyHarvest(to);
}
```
([Layer 8](sources/LBP_88886f/src_LBP.sol#L705-L714))

The comment states the assumption that the attack breaks: the pair **can** hold hashrate. The skip is why its
`userIndex` was still 0. Creating the credit doesn't set it either, because minting hashrate
[skips the harvest](sources/LBPHashrate_5E3cBc/src_LBPHashrate.sol#L603-L616) as well.

### 3. The first harvest pays from the beginning

```solidity
function _harvest(address user) internal {
    if (user == DEAD) return;                         // ⚠️ excludes the burn address, not the pair
    _tickEmission();

    uint256 hash = balanceOf(user);
    uint256 accStatic = staticAccPerShare;

    if (hash > 0) {
        uint256 delta = accStatic - userIndex[user];  // ⚠️ pair: accStatic - 0
        if (delta > 0) {
            uint256 staticReward = (hash * delta) / 1e18;
            if (staticReward > 0) {
                lbp.mintReward(user, staticReward);   // ⚠️ new tokens land in the pool
```
([_harvest](sources/LBPHashrate_5E3cBc/src_LBPHashrate.sol#L711-L746))

The hashrate token's own `transferFrom` runs `_harvest` for the sender. A transfer of 0 needs no allowance, so anyone
can harvest for any address, including the pair.

---

## Root cause — why it was possible

**The code assumes that the pair never holds hashrate, but nothing enforces it.** Each part is reasonable if the
assumption holds, and together they fail when it doesn't:

1. `_stagePending` accepts the pair as the liquidity provider.
2. The transfer hook skips the pair, so its start point stays at 0.
3. `_harvest` pays any address except the burn address.

The result is a reward for time that never passed. The pair had held its hashrate for less than one transaction. It was
paid for the whole life of the contract.

### Why the payment can be stolen

A PancakeSwap pair compares its real balance with its recorded reserve. Whatever is above the reserve counts as the
trader's payment. After the harvest:

| | LBP |
|---|---:|
| Pair's recorded reserve | 411.95 |
| Reward minted into the pair | 115,092 |
| Attacker's own LBP, after tax | 9,705.66 |
| **Counted as the attacker's payment** | **124,797.82** |

### What the flash loans do

They set the size of the credit. Hashrate is worth twice the USDT value of the liquidity added
(`2 × lpDelta × currentRUsdt / currentTotalLp`), so a very large deposit gives a very large credit. The payment is that
credit multiplied by the pair's missing history.

The size alone pays nothing. If the credit had gone to the attacker, their start point would have been current, and the
reward in the same block would have been 0. Valuing hashrate from the pool's current reserves is still a weakness: it
lets someone with borrowed money claim an oversized share of **future** rewards. The source code mentions this risk.

---

## Preconditions

- `tradingOpened == true` so swaps, staging, and harvest all run
  ([output.txt:1795](output.txt)).
- `factory.feeTo() != address(0)` (true on BSC PancakeSwap) so the `kLastChanged`
  settle trigger fires after `pair.mint` ([output.txt:1781](output.txt)).
- `skim(pair)` can be called while the pair holds extra LBP and USDT. Anyone can do this on a PancakeSwap pair.
- The pair's reward start point was never set. It could not be, because LBP skips the pair.
- Enough capital for a large credit. The attacker used flash liquidity: a **7,772,960 USDT** Moolah flash loan
  ([output.txt:1623](output.txt)) plus a **34,088,305 USDT** transient Pancake
  Vault `take` ([output.txt:1637](output.txt)), all repaid intra-transaction.
- A referral bind for the coordinator (`bindReferral(REFERRAL_ROOT)`,
  [test/LBP_exp.sol#L202](test/LBP_exp.sol#L202), [output.txt:1883](output.txt))
  so the staging/credit pipeline treats it as a legitimate participant.

---

## Attack walkthrough (with on-chain numbers from the trace)

Pair convention: `reserve0 = USDT`, `reserve1 = LBP`. Amounts are raw 18-decimal
wei with human approximations in parentheses.

| # | Step | USDT reserve (r0) | LBP reserve (r1) | Effect |
|---|------|------------------:|-----------------:|--------|
| 0 | **Initial** `getReserves` ([output.txt:1647](output.txt)) | 439,363,604,173,946,711,436,972 (~439,363) | 10,745,156,000,864,319,009,216 (~10,745) | Honest pool. |
| 1 | **Flash funding** — Moolah flashLoan 7,772,960,679,833,989,887,601,242 USDT (~7,772,960, [output.txt:1623](output.txt)) + Vault `take` 34,088,305,166,977,891,414,858,299 USDT (~34,088,305, [output.txt:1637](output.txt)) | 439,363 | 10,745 | ~41.8M USDT of working capital assembled. |
| 2 | **Seed buy** — 1,000 USDT → 24.34 LBP, then stage 99% as LP to the pair; `flushPol()` + `bindReferral` ([output.txt:1655](output.txt), [output.txt:1784](output.txt)) | ~441,281 | ~10,743 | Establishes a registered LP position + referral binding. |
| 3 | **Dust buy** — 1 USDT → 0.0243 LBP ([output.txt:1898](output.txt)) | ~441,282 | ~10,743 | Keeps the staging pipeline warm. |
| 4 | **Pump buy** — swap **15,000,000 USDT → 10,435.99 LBP** out ([output.txt:1942](output.txt), [output.txt:1972](output.txt)) | **15,441,282,681,526,288,340,827,033** (~15,441,282) | **307,784,513,904,688,445,911** (~307.78) | LBP reserve down ~97%. The next liquidity add will be worth much more USDT. |
| 5 | **Stage 2nd LP into the pair** — `skim` then `mint(coordinator)` against the USDT-heavy pool; pair USDT balance pre-mint 21,231,763,687,098,646,468,637,170 (~21,231,763) ([output.txt:2023-2079](output.txt)) | **21,231,763,687,098,646,468,637,170** (~21,231,763) | 411,950,335,329,306,441,825 (~411.95) | `skim(pair)` records the **pair** as the provider. The LP tokens go to the attacker. |
| 6 | **Credit + harvest** — `lbp.transfer(self, 0)` settles the add and gives the pair 10,737,333 hashrate ([output.txt:2098](output.txt)). `hashrate.transferFrom(LBP_PAIR, dead, 0)` → `_harvest(LBP_PAIR)` mints **StaticReward 115,092,160,566,309,673,441,530 LBP** (~115,092) into the pair ([output.txt:2119-2125](output.txt)) | 21,231,763 (unchanged) | pair LBP balance → **125,209,771,838,761,891,641,848** (~125,209) ([output.txt:2330](output.txt)) | ⚠️ ~115,092 LBP appears in the pool's balance with **no matching USDT inflow**. |
| 7 | **Dump** — sell 124,797,821,503,432,585,200,023 LBP in (~124,797 after sell-tax) → **21,161,734,961,522,734,412,592,103 USDT** out (~21,161,734) ([output.txt:2318-2320](output.txt)) | **70,028,725,575,912,056,045,067** (~70,028) ([output.txt:2331](output.txt)) | 125,209,771,838,761,891,641,848 (~125,209) | USDT reserve drained from ~21.2M to ~70,028. |
| 8 | **Repay** — Vault `settle` 34,088,305 USDT ([output.txt:2340](output.txt)) + Moolah 7,772,960 USDT ([output.txt:2353](output.txt)) | — | — | All flash liquidity returned in-tx. |
| 9 | **Cash out** — leftover **369,334,911,156,936,955,294,506 USDT** (~369,334, [output.txt:2364](output.txt)) → **597,411,358,371,332,352,817 WBNB** (~597.41, [output.txt:2368](output.txt)) → unwrap → 5 BNB builder, **592.41 BNB** profit ([output.txt:2404](output.txt)) | — | — | Net **+592.41 BNB**. |

The profit comes from step 6. The 115,092 new LBP let the attacker take back the USDT they put in, plus **369,335 USDT**
that belonged to the pool.

### Profit / loss accounting (BNB)

| Item | Amount (wei) | ~Human |
|---|---:|---:|
| Profit receiver BNB before | 0 | 0 |
| WBNB obtained from leftover USDT | 597,411,358,371,332,352,817 | ~597.41 |
| Builder tip (paid out) | 5,000,000,000,000,000,000 | 5.00 |
| **Net profit forwarded (asserted in PoC)** | **592,411,358,371,332,352,817** | **~592.41** |
| PoC assertion threshold (`assertGt`) | 590,000,000,000,000,000,000 | 590.00 |
| `@KeyInfo` reported total lost | — | **610.56 BNB** |

The PoC asserts `bnbProfit > 590 ether` ([test/LBP_exp.sol#L129](test/LBP_exp.sol#L129))
and the trace logs the exact realized profit of **592.411358371332352817 BNB**
([output.txt:1565](output.txt), [output.txt:2414](output.txt)). The `@KeyInfo`
headline of 610.56 BNB reflects the full attacker take including the builder tip
and value not routed through the profit receiver in the live incident.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attack coordinator
    participant M as Moolah (flash USDT)
    participant V as Pancake Vault
    participant P as LBP/USDT Pair
    participant L as LBP token
    participant H as LBPHashrate

    Note over P: Initial reserves<br/>439,363 USDT / 10,745 LBP

    rect rgb(255,243,224)
    Note over A,V: Assemble ~41.8M USDT working capital
    A->>M: flashLoan(USDT, 7,772,960)
    A->>V: lock() + take(USDT, 34,088,305)
    end

    rect rgb(227,242,253)
    Note over A,L: Seed LP + bind referral
    A->>P: buy 1,000 USDT -> 24.34 LBP, stage 99% as LP
    A->>H: bindReferral(REFERRAL_ROOT)
    end

    rect rgb(255,235,238)
    Note over A,P: Buy LBP with 15M USDT
    A->>P: swap 15,000,000 USDT -> 10,435.99 LBP out
    Note over P: 15,441,282 USDT / 307.78 LBP
    end

    rect rgb(243,229,245)
    Note over A,H: Make the pair a miner, then harvest
    A->>P: send LBP + USDT, then skim(pair)
    P->>L: transfer LBP from pair to pair
    Note over L: records the PAIR as the provider
    A->>P: mint(coordinator): LP goes to the attacker
    A->>L: transfer(self, 0) to settle
    L->>H: notifyCredit(pair)
    Note over H: pair gets 10,737,333 hashrate<br/>its start point is still 0
    A->>H: transferFrom(LBP_PAIR, dead, 0)
    H->>H: _harvest(pair): pays since launch
    H->>L: mintReward(LBP_PAIR, 115,092 LBP)
    Note over P: pair LBP balance -> 125,209 (no USDT in) ⚠️
    end

    rect rgb(255,205,210)
    Note over A,P: Dump the minted LBP
    A->>P: swap 124,797 LBP -> 21,161,734 USDT out
    Note over P: 70,028 USDT / 125,209 LBP (drained)
    end

    A->>V: settle 34,088,305 USDT
    A->>M: repay 7,772,960 USDT
    A->>A: 369,334 USDT -> 597.41 WBNB -> 592.41 BNB profit
```

### Pool state evolution

```mermaid
flowchart TD
    S0["Stage 0 - Initial<br/>USDT 439,363 | LBP 10,745<br/>before the attack"]
    S1["Stage 1 - After seed LP + dust<br/>USDT ~441,282 | LBP ~10,743"]
    S2["Stage 2 - After 15M USDT pump<br/>USDT 15,441,282 | LBP 307.78"]
    S3["Stage 3 - After 2nd LP mint<br/>USDT 21,231,763 | LBP 411.95<br/>the PAIR gets the mining credit"]
    S4["Stage 4 - After harvest mint<br/>USDT 21,231,763 | LBP 125,209<br/>⚠️ +115,092 LBP, 0 USDT in"]
    S5["Stage 5 - After LBP dump<br/>USDT 70,028 | LBP 125,209<br/>USDT side drained"]

    S0 -->|"seed LP + dust buys"| S1
    S1 -->|"swap 15M USDT in"| S2
    S2 -->|"skim + mint(coordinator)"| S3
    S3 -->|"harvest the pair -> mintReward(pair)"| S4
    S4 -->|"sell 124,797 LBP"| S5

    style S4 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S5 fill:#c8e6c9,stroke:#2e7d32
```

### How the pair became a miner

```mermaid
flowchart TD
    A["attacker sends LBP + USDT to the pair<br/>recorded provider: attacker"] --> B["pair.skim(pair)<br/>the pair sends LBP to itself"]
    B --> C["recorded provider: the PAIR"]
    C --> D["pair.mint(attacker)<br/>LP tokens go to the attacker"]
    D --> E["settle: 10,737,333 hLBP<br/>credited to the PAIR"]
    E --> F["transferFrom(pair, DEAD, 0)<br/>harvests the pair"]
    F --> G["reward = hashrate x (accumulator - 0)<br/>start point was never set"]
    G --> H(["115,092 LBP minted into the pool"])

    style C fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Why each magic number

- **`expectedFlashUsdt = usdt.balanceOf(MOOLAH_PROXY)` (7,772,960 USDT)**
  ([test/LBP_exp.sol#L161-L162](test/LBP_exp.sol#L161-L162)): borrow *all* USDT the
  Moolah pool can lend — maximum cheap working capital, repaid in the same tx.
- **Pancake Vault `take(USDT, …, vaultUsdt)` (34,088,305 USDT)**
  ([test/LBP_exp.sol#L190-L191](test/LBP_exp.sol#L190-L191)): a transient
  flash-accounting `take` that adds the Vault's entire USDT balance to the
  attacker's spend, repaid via `sync`/`settle` ([output.txt:2336-2349](output.txt)).
  Together with Moolah this is the ~41.8M USDT needed to dominate the pool.
- **`firstBuyUsdt = 1000 ether`** ([test/LBP_exp.sol#L194](test/LBP_exp.sol#L194)):
  buy a modest amount of LBP so 99% of it can be staged as a registered LP position
  — establishes the attacker as a legitimate participant and warms the staging
  pipeline before the pump.
- **`dustBuyUsdt = 1 ether`** ([test/LBP_exp.sol#L195](test/LBP_exp.sol#L195)): a
  1-USDT buy to nudge the staging/settle state without moving the price.
- **`pumpBuyUsdt = 15_000_000 ether`** ([test/LBP_exp.sol#L196](test/LBP_exp.sol#L196)): makes the pool hold 15.4M USDT,
  so that the next liquidity add is worth a lot of USDT and earns a large mining credit.
- **`stagedLbp` and `stagedUsdt = … * 3 / 8`** ([test/LBP_exp.sol#L236-L240](test/LBP_exp.sol#L236-L240)): the second
  liquidity add, 3/8 of the pool. It decides how many LP tokens, and so how much hashrate, are created.
- **`skim(LBP_PAIR)`** ([test/LBP_exp.sol#L243](test/LBP_exp.sol#L243)): the key call. It changes the recorded provider
  from the attacker to the pair.
- **`lbp.transfer(address(this), 0)` and `hashrate.transferFrom(LBP_PAIR, dead, 0)`**
  ([test/LBP_exp.sol#L209-L210](test/LBP_exp.sol#L209-L210)): two transfers of nothing. The first gives the pair its
  credit, and the second pays its rewards.
- **`builderPayment = 5 ether`** ([test/LBP_exp.sol#L169](test/LBP_exp.sol#L169)):
  a fixed 5 BNB tip to the block builder (`0x4848489f…`) — standard MEV bribe to
  get the bundle landed.

---

## Remediation

1. **Never credit or pay the pair.** Reject it where the provider is recorded and again where rewards are paid. The code
   already had this rule in a comment; it should be a check.
2. **Set the start point when hashrate is created.** A new holder should begin at the current accumulator. Then a wrong
   recipient would have earned nothing in the same block.
3. **List the addresses that can send tokens.** `skim`, `burn` and flash swaps all make a pair the sender. Test each
   hook with `from == pair`, `to == pair` and both.
4. **Don't value rewards from the pool's current reserves.** Use an average price over time. This doesn't cause the theft
   here, but it lets borrowed money claim an oversized share of future rewards.
5. **Don't run payments on a zero-value `transferFrom`.** Anyone can call it for any address.

---

## Fix

**Never pay mining rewards to the LBP/USDT pair.** `LBPHashrate._harvest()` now returns early
for the AMM pair, exactly as it already does for `DEAD`. That is the whole change: one line in
`src/LBPHashrate.sol`, no storage layout, constructor, immutable or interface change (`pair` is
an existing immutable).

```diff
     function _harvest(address user) internal {
-        if (user == DEAD) return;
+        if (user == DEAD || user == address(pair)) return; // the AMM pair never receives mining rewards
         _tickEmission();
 
         uint256 hash = balanceOf(user);
```

**Why it stops the exploit.** The attack makes the pair a hashrate holder: in
`_stageSecondLbpLiquidity` the `skim(LBP_PAIR)` sends LBP from the pair to the pair, so LBP's
staging hook records the pair as the LP source, and the next operation settles the add with
`notifyCredit(pair, …)`, minting **10,737,333** hashrate to the pair (the LP itself goes to the
attack contract). The zero-value `hashrate.transferFrom(LBP_PAIR, dead, 0)` needs no allowance
and runs `_harvest(pair)`. The pair's reward index had never been synced (LBP skips harvesting
the pair, and the mint path skips harvest), so on the original code this paid out
**115,092 LBP** straight into the pair's balance, plus a 92,074 LBP dynamic share to RefVault.
With the fix, `_harvest(pair)` returns before paying anything: no LBP is minted, the pair's
balance stays equal to its reserve, and the dump only sells the attacker's own LBP
(9,705.66 LBP into the pair for 20,365,209 USDT, instead of 124,797 LBP for 21,161,734 USDT).
After settling the Pancake Vault the attacker is about 427,190 USDT short of Moolah's
7,772,960 USDT, Moolah's repayment pull fails, and the whole attack reverts with
`transferFrom reverted`. The pair keeps its 439,363 USDT; the profit receiver gets 0 BNB.

**Provenance.** SlowMist's analysis
([x.com/SlowMist_Team](https://x.com/SlowMist_Team/status/2067424733747122259)) names the cause:
a zero-value `LBPHashrate.transferFrom(pair, DEAD, 0)` bypasses the allowance check and runs
`_harvest(pair)`, whose `LBP.mintReward(pair, reward)` raises the pair's balance but not its
reserve, so the attacker can swap the pool's USDT out. LBP is immutable with no admin keys, and
no fix, redeploy or project statement was found, so the code fix of that cause is ours. It
enforces the protocol's own rule: LBP's `_update` skips harvesting the pair because the "pair
holds no hashrate by construction", and `LBP.balanceOf(pair)` ignores pending rewards. The
zero-value `transferFrom` is left alone: harvesting another holder only pays that holder its own
reward. The
attacker's own `balanceOf` never shows pending rewards (`pendingRewards` returns 0): the profit
is the LBP minted into the pair, not an inflated attacker balance.

**Verified with Foundry.** The patched source
([patch/src/src/LBPHashrate.sol](patch/src/src/LBPHashrate.sol)) is compiled with the on-chain
contract's exact compiler settings (bytecode match, immutables carried over) and etched over the
live `LBPHashrate` at the fork block
([patch/runtime/](patch/runtime/0x5e3cbc82d020be91a989eb747934104e9ab585fe.hex)).
[test/LBP_patch.sol](test/LBP_patch.sol) runs the same `LBPAttack` against both versions:

```bash
_shared/run_poc.sh 2026-06-LBP_exp --match-path test/LBP_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_pairDrained` (control, original code) | PASS: profit receiver +592.411358371332352817 BNB; pair USDT 439,363.60 → 70,028.73 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `transferFrom reverted`; 0 BNB profit; pair USDT, pair LBP and LBP supply unchanged |
| `test_vulnerable_pairHarvestMintsIntoPool` (control) | PASS: hashrate sent to the pair, a day later the zero-value poke mints 0.305 LBP into the pair |
| `test_patched_pairHarvestMintsNothing` | PASS: the same poke mints 0 LBP into the pair |
| `test_patched_lpProviderStillEarnsRewards` (mining still works) | PASS: an honest addLp is credited 9,534.35 hashrate and `claim()` pays 1.22 LBP after one day |

The PoC's own `testExploit` fails before and after the patch with `CreateCollision`: the fork
state already has code at the historical attack-deployer address.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `LBPHashrate`. "Go to the fix" stops at the pair's harvest in the
zero-value `transferFrom`: the new check on line 712 returns before anything is minted.

---

## How to reproduce

The PoC runs **offline** against a local anvil fork served from the bundled
`anvil_state.json` (the test does `vm.createSelectFork("http://127.0.0.1:8546",
104727183)`, [test/LBP_exp.sol#L96-L97](test/LBP_exp.sol#L96-L97)); the shared
harness starts anvil for you):

```bash
_shared/run_poc.sh 2026-06-LBP_exp --mt testExploit -vvvvv
```

- No public RPC is required — the fork state is local. `foundry.toml` pins
  `evm_version = 'cancun'` ([foundry.toml#L6](foundry.toml)), which the Pancake
  Vault transient-storage `lock`/`take`/`settle` flow relies on.
- Chain is BSC (chainId 56); explorer links resolve on bscscan.com.
- Result: `[PASS] testExploit()` with `Profit receiver BNB profit:
  592.411358371332352817`.

Expected tail (from [output.txt:1561-1566](output.txt) and
[output.txt:2420](output.txt)):

```
Ran 1 test for test/LBP_exp.sol:ContractTest
[PASS] testExploit() (gas: 6124863)
Logs:
  Attacker Before exploit BNB Balance: 0.000000000000000000
  Profit receiver BNB profit: 592.411358371332352817
  Attacker After exploit BNB Balance: 592.411358371332352817

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 32.34s
```

---

*Reference: DefimonAlerts — https://x.com/DefimonAlerts/status/2067329401977532429 (LBP / Little Boy Plus, BSC, 610.56 BNB).*

# WHALE Exploit — The Pool Itself Becomes a Miner and Is Paid Every Reward Since Launch

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/defi/reward-accounting · vuln/defi/pair-reserve-desync

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains several unrelated
> PoCs that do not all compile together, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [src_WHALE.sol](sources/WHALE_ABC79B/src_WHALE.sol),
> [src_WHALEHashrate.sol](sources/WHALE_ABC79B/src_WHALEHashrate.sol),
> [src_PolVault.sol](sources/PolVault_1D95B6/src_PolVault.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$3,460 — **3,460.42 USDT** forwarded to the attacker EOA after repaying every borrow ([output.txt:2249](output.txt)) |
| **Vulnerable contract** | `WHALE` token (v8/v9) — [`0xABC79B7C5a0f1fE0aC55fcB7E659D5817E530123`](https://bscscan.com/address/0xABC79B7C5a0f1fE0aC55fcB7E659D5817E530123#code); reward sibling `WHALEHashrate` [`0x436C1758e9A9458b54187A2774e0Ac32De223691`](https://bscscan.com/address/0x436C1758e9A9458b54187A2774e0Ac32De223691) |
| **Victim pool** | WHALE/USDT PancakeV2 pair — [`0xdD3190246D90E20EbE93378B004836dcb4Bd4D59`](https://bscscan.com/address/0xdD3190246D90E20EbE93378B004836dcb4Bd4D59) |
| **Attacker EOA** | [`0xa27eae743cd8c03e9b7c25ebf43dadbbc6df9bfa`](https://bscscan.com/address/0xa27eae743cd8c03e9b7c25ebf43dadbbc6df9bfa) |
| **Attack contract** | `0x4ce3e5dea552d1440a8cd766a13a6384ea4d1386` (PoC deploys logic at `0x6d4DCE5C6972127F4fF40354F5eFC31bF7e30719`) |
| **Attack deployer** | `0x6d4dce5c6972127f4ff40354f5efc31bf7e30719` |
| **Attack tx** | [`0xf8f431b392a50eb997ecae2e35668d6dd4dc8568d002057600d2532e18f36d86`](https://bscscan.com/tx/0xf8f431b392a50eb997ecae2e35668d6dd4dc8568d002057600d2532e18f36d86) |
| **Funding sources** | Moolah USDT flash loan (`0x8F73b65B…`) + Pancake Infinity Vault `lock`/`take` (`0x238a3588…`) |
| **Chain / block / date** | BSC (chainId 56) / fork 104,744,230 / June 2026 |
| **Compiler** | Solidity v0.8.35 (impl `v0.8.35+commit.47b9dedd`), optimizer **enabled, 1000 runs** (per `_meta.json`); trace compiled with Solc 0.8.34 |
| **Bug class** | The mining system credits the trading pair as a miner. The pair's reward start point was never set, so its first harvest pays for the whole history |

---

## TL;DR

WHALE pays mining rewards to people who add liquidity to its trading pool. The attacker tricked it into recording the pool itself as a miner. The contract had never noted when the pool started mining, so it paid the pool rewards as if it had mined since launch. 293,639 new WHALE appeared in the pool, and the attacker swapped them for the pool's USDT.

1. The attacker borrows about 41.8 million USDT in flash loans and buys WHALE with 15,000,000 USDT.
2. They send WHALE and USDT to the pair to add liquidity. Before finishing, they call `pair.skim(pair)`
   ([output.txt:2016](output.txt)). The pair sends its extra tokens to itself. WHALE sees tokens arriving at the pair
   **from the pair**, and records the pair as the person adding liquidity.
3. `pair.mint()` gives the LP tokens to the attacker, but the mining credit goes to the recorded name: the pair gets
   **10,434,499 hWHALE** ([output.txt:2091](output.txt)).
4. They call `hashrate.transferFrom(pair, DEAD, 0)`. Moving zero needs no permission, and it pays the pair's pending
   rewards. The pair's start point is still 0, so the contract mints **293,639 WHALE** into the pair
   ([output.txt:2113-2118](output.txt)).
5. The pair treats tokens above its recorded reserve as a payment. The attacker calls `swap()` and receives
   **20,632,911 USDT** ([output.txt:2201-2213](output.txt)). They repay the loans and keep 3,460.42 USDT.

---

## Background — what WHALE does

`WHALE` ([source](sources/WHALE_ABC79B/src_WHALE.sol)) is an immutable (no-owner)
ERC-20 on BSC whose `_update` hook implements a 15-layer "protocol heart"
([src_WHALE.sol:648-1028](sources/WHALE_ABC79B/src_WHALE.sol#L648-L1028)). The
parts that matter for this exploit:

- **Method-B LP tracking.** Any WHALE transfer into the pair that looks like an
  `addLiquidity` (USDT already donated, `usdtBalance > rUSDT`) gets *staged*
  (`_stagePending`, Layer 8c). On the next pair op that changes `kLast` /
  `totalSupply`, Layer 7a *settles* it: it cross-calls
  `WHALEHashrate.notifyCredit`, which records the LP and mints the adder a
  **hashrate** balance.
- **Hashrate → mining emission.** Hashrate is a balance in the sibling hWHALE
  token. Every transfer auto-harvests both endpoints
  (`hashrate.notifyHarvest`, Layer 8,
  [src_WHALE.sol:899-902](sources/WHALE_ABC79B/src_WHALE.sol#L899-L902)),
  materializing the accumulated mining emission as freshly-minted WHALE via the
  `onlyHashrate`-gated `awardMiningEmission`
  ([src_WHALE.sol:581-606](sources/WHALE_ABC79B/src_WHALE.sol#L581-L606)).
- **Each holder has a start point.** `userIndex[user]` stores the reward accumulator at the holder's last payment, so
  they are paid only for the time since then. For an address that was never harvested, it is 0.
- **PolVault.** A protocol-owned-liquidity manager. `flushPol()` is
  permissionless ([src_PolVault.sol:176-178](sources/PolVault_1D95B6/src_PolVault.sol#L176-L178));
  it swaps half its WHALE buffer for USDT and re-adds liquidity, bracketed by
  `onPolStart`/`onPolEnd` callbacks into WHALE.
- **Dynamic sell tax** (5–20%) is the intended defence that makes a naive
  pump-addLp-dump round-trip net-negative.

On-chain parameters / reserves at the fork block (read from the trace):

| Parameter | Value | Source |
|---|---|---|
| WHALE total supply cap (`TOTAL_SUPPLY`) | 21,000,000 WHALE | [src_WHALE.sol:124](sources/WHALE_ABC79B/src_WHALE.sol#L124) |
| Mining cap (`MINING_MAX = 21M − 21K`) | 20,979,000 WHALE | [src_WHALE.sol:129](sources/WHALE_ABC79B/src_WHALE.sol#L129) |
| hashrate formula | `2 × lpDelta × currentRUsdt / currentTotalLp` | [src_WHALEHashrate.sol:333](sources/WHALE_ABC79B/src_WHALEHashrate.sol#L333) |
| Pair `token0 / token1` | USDT (r0) / WHALE (r1) | [src_WHALE.sol:637-640](sources/WHALE_ABC79B/src_WHALE.sol#L637-L640) |
| Initial pair reserve — WHALE (r1) | 958,537,054,456,098,737,991 (~958.5 WHALE) | [output.txt:1640](output.txt) |
| Initial pair reserve — USDT (r0) | 3,496,285,816,145,076,139,252 (~3,496 USDT) | [output.txt:1640](output.txt) |
| Initial pair LP totalSupply | 1,827,516,524,814,644,662,828 (~1,827 LP) | [output.txt:1651](output.txt) |
| Attacker pre-balance (USDT) | 1,000,000,000,000,000 (0.001 USDT) | [output.txt:1595](output.txt) |

Note the trace's `getReserves()` returns `(r0=USDT, r1=WHALE)`; WHALE's
`_getReserves()` swaps them so that internally `rWHALE = r1`, `rUSDT = r0`
([src_WHALE.sol:637-640](sources/WHALE_ABC79B/src_WHALE.sol#L637-L640)). The
~3,496 USDT / ~958.5 WHALE pool is tiny — the entire heist nets only ~$3.5K.

---

## The vulnerable code

### 1. The pair can be recorded as the liquidity provider (the bug)

When WHALE arrives at the pair together with USDT, the token assumes that someone is adding liquidity. It stores the
sender's address, to give them mining credit once the LP tokens exist:

```solidity
// _stagePending(...)
lastTransfer = from;          // ⚠️ `from` can be the pair itself
```
([_stagePending, L1191-L1193](sources/WHALE_ABC79B/src_WHALE.sol#L1191-L1193))

`pair.skim(pair)` makes the pair transfer its extra WHALE to itself. Then `from == pair`, and the pair's address replaces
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
([Layer 8](sources/WHALE_ABC79B/src_WHALE.sol#L896-L902))

The comment states the assumption that the attack breaks: the pair **can** hold hashrate. The skip is why its
`userIndex` was still 0. Creating the credit doesn't set it either, because minting hashrate
[skips the harvest](sources/WHALE_ABC79B/src_WHALEHashrate.sol#L562-L574) as well.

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
                whale.awardMiningEmission(user, staticReward);   // ⚠️ new tokens land in the pool
```
([_harvest](sources/WHALE_ABC79B/src_WHALEHashrate.sol#L672-L707))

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

| | WHALE |
|---|---:|
| Pair's recorded reserve | 0.489 |
| Reward minted into the pair | 293,639 |
| Attacker's own WHALE, after tax | 890.00 |
| **Counted as the attacker's payment** | **294,529.36** |

### What the flash loans do

They set the size of the credit. Hashrate is worth twice the USDT value of the liquidity added
(`2 × lpDelta × currentRUsdt / currentTotalLp`), so a very large deposit gives a very large credit. The payment is that
credit multiplied by the pair's missing history.

The size alone pays nothing. If the credit had gone to the attacker, their start point would have been current, and the
reward in the same block would have been 0. Valuing hashrate from the pool's current reserves is still a weakness: it
lets someone with borrowed money claim an oversized share of **future** rewards. The source code mentions this risk.

---

## Preconditions

- **A WHALE/USDT PancakeV2 pair with live Method-B tracking** so that
  `addLiquidity` mints hashrate via `notifyCredit`.
- **`skim(pair)` can be called while the pair holds extra WHALE and USDT.** Anyone can do this on a PancakeSwap pair.
- **The pair's reward start point was never set.** It could not be, because WHALE skips the pair.
- **Enough capital for a large credit.** The attacker borrowed 7,772,960 USDT from Moolah
  ([output.txt:1616](output.txt)) and took 34,075,340 USDT from the Pancake Infinity Vault
  ([output.txt:1630](output.txt)), and repaid both in the same transaction.
- No special role or signature — every entry point used is permissionless.

---

## Attack walkthrough (with on-chain numbers from the trace)

The pair is `token0 = USDT (r0)`, `token1 = WHALE (r1)`. All reserve figures
below are raw 18-decimal wei taken directly from `Sync` events / `getReserves()`
returns; human approximations in parentheses.

| # | Step | USDT reserve (r0) | WHALE reserve (r1) | Effect |
|---|------|------------------:|-------------------:|--------|
| 0 | **Initial** ([output.txt:1640](output.txt)) | 3,496,285,816,145,076,139,252 (~3,496) | 958,537,054,456,098,737,991 (~958.5) | Honest pool, LP TS ~1,827 ([output.txt:1651](output.txt)). |
| 1 | **Borrow** 7,772,960 USDT (Moolah, [output.txt:1616](output.txt)) + **take** 34,075,340 USDT (Infinity Vault, [output.txt:1630](output.txt)) | — | — | ~41.8M USDT working capital assembled, repaid later. |
| 2 | **Buy #1** — send 1,000 USDT in, swap out ~212.77 WHALE ([output.txt:1642-1648](output.txt)) | 4,496,285,816,145,076,139,252 (~4,496) | 745,767,520,940,554,189,245 (~745.8) | Small priming buy; reserves move toward WHALE-scarce. |
| 3 | **Add LP #1** — return ~210.64 WHALE (post-tax ~168.5, [output.txt:1729](output.txt)) + 1,282.8 USDT ([output.txt:1747](output.txt)), then `pair.mint` ([output.txt:1753](output.txt)) | 5,779,088,578,120,016,856,387 (~5,779) | 914,280,991,484,865,471,853 (~914.3) | First LP minted (Sync [output.txt:1762](output.txt)); LP TS ~2,240. |
| 4 | **`flushPol()`** ([output.txt:1771](output.txt)) — onPolStart harvest, swap half buffer, re-add LP ([output.txt:1840](output.txt)) | 5,777,575,157,068,751,717,108 (~5,777, [output.txt:1849](output.txt)) | 946,813,905,080,141,075,999 (~946.8) | Re-baselines `lastTotalLp`; LP TS ~2,280 ([output.txt:1860](output.txt)). |
| 5 | **Buy #2** — send **15,000,000 USDT** in ([output.txt:1926](output.txt)), swap out ~946.3 WHALE ([output.txt:1932](output.txt)) | **15,005,778,575,157,068,751,717,108 (~15,005,778)** | 365,458,916,034,841,108 (~0.365) | The pool now holds 15M USDT, so the next liquidity add will be worth much more; WHALE reserve nearly emptied (Sync [output.txt:1965](output.txt)). |
| 6 | **Add LP #2** — donate 5,627,166 USDT ([output.txt:2010](output.txt)), `skim` ([output.txt:2016](output.txt)) + ~0.13 WHALE ([output.txt:2024](output.txt)), `pair.mint` ([output.txt:2063](output.txt)) | 20,632,945,540,840,969,533,611,023 (~20,632,945) | 489,143,917,930,382,646 (~0.489) | `skim(pair)` records the **pair** as the provider. The LP tokens go to the attacker (Sync [output.txt:2072](output.txt)); the attacker gets ~771.98 LP ([output.txt:2071](output.txt)); LP TS ~3,053 ([output.txt:2083](output.txt)). |
| 7 | **Settle** — `WHALE.transfer(self,0)` ([output.txt:2081](output.txt)) → `notifyCredit(lpDelta=771.98, rUsdt=20,632,945, TS=3,053)` ([output.txt:2090](output.txt)) | unchanged | unchanged | hashrate minted = `2×771.98×20,632,945/3,053 =` **10,434,499 hWHALE**, credited **to the pair** ([output.txt:2091](output.txt)). |
| 8 | **Harvest emission** — `transferFrom(pair, DEAD, 0)` ([output.txt:2111](output.txt)) pays the pair as if it had mined since launch | unchanged | **+293,639 WHALE into pair** | 293,639,353,231,872,683,566,435 WHALE minted to the pair ([output.txt:2113-2118](output.txt)); pair WHALE balance now ~294,529 ([output.txt:2196](output.txt)). |
| 9 | **Dump** — swap ~294,529 WHALE → **20,632,911 USDT out** ([output.txt:2197-2201](output.txt)) | **34,352,288,295,312,984,566 (~34.35)** | 294,529,846,944,669,118,450,853 (~294,529) | USDT reserve drained back out (Sync [output.txt:2212](output.txt)); attacker holds ~20.6M USDT. |
| 10 | **Repay** — Infinity Vault 34,075,340 USDT ([output.txt:2221](output.txt)) + Moolah 7,772,960 USDT ([output.txt:2236](output.txt)) | — | — | Both temporary funding sources cleared. |
| 11 | **Profit out** — forward residue to EOA: **3,460.42 USDT** ([output.txt:2248-2249](output.txt)) | — | — | Final attacker USDT balance 3,460.42 ([output.txt:2258](output.txt)). |

The bug is in steps 6 to 8: the pair is recorded as the provider, gets the credit, and is paid for its missing history.

### Profit / loss accounting (USDT, raw wei)

| Item | Amount (wei) | ~Human |
|---|---:|---:|
| Attacker USDT before exploit | 1,000,000,000,000,000 | 0.001 |
| USDT swapped out in final dump ([output.txt:2202](output.txt)) | 20,632,911,188,552,674,220,626,457 | ~20,632,911 |
| − Repay Pancake Infinity Vault ([output.txt:2221](output.txt)) | 34,075,340,755,694,371,315,360,124 | ~34,075,340 |
| − Repay Moolah flash loan ([output.txt:2236](output.txt)) | 7,772,960,679,833,989,887,601,242 | ~7,772,960 |
| Contract residue forwarded to EOA ([output.txt:2248](output.txt)) | 3,460,420,106,798,498,015,407 | ~3,460.42 |
| **Attacker USDT after exploit** ([output.txt:2258](output.txt)) | **3,460,421,106,798,498,015,407** | **~3,460.42** |
| **Net profit (asserted `> 3400 ether`)** | **3,460,420,106,798,498,015,407** | **~3,460.42** |

Most of the 20.6M USDT is the attacker's own money coming back. The rest came from the pool, which held only 3,496 USDT
before the attack and 34 USDT after it. The PoC asserts `profit > 3400 ether`
([WHALE_exp.sol:104](test/WHALE_exp.sol#L104)), and the result is 3,460.42.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant M as Moolah (flash USDT)
    participant V as Pancake Infinity Vault
    participant P as WHALE/USDT Pair
    participant W as WHALE token
    participant H as WHALEHashrate

    Note over P: Initial ~3,496 USDT / ~958.5 WHALE

    rect rgb(255,243,224)
    Note over A,V: Assemble throw-away capital
    A->>M: flashLoan(USDT, 7,772,960)
    A->>V: lock + take(USDT, 34,075,340)
    end

    rect rgb(227,242,253)
    Note over A,W: Prime + first LP + flushPol
    A->>P: buy #1 (1,000 USDT in)
    A->>P: addLp #1 (whale + 1,282 USDT) → pair.mint
    A->>P: PolVault.flushPol() (re-baseline staging)
    end

    rect rgb(255,235,238)
    Note over A,P: Buy WHALE with 15M USDT
    A->>P: buy #2 — 15,000,000 USDT in
    Note over P: USDT reserve → ~15,005,778
    end

    rect rgb(243,229,245)
    Note over A,H: Make the pair a miner, then harvest
    A->>P: send WHALE + 5,627,166 USDT, then skim(pair)
    P->>W: transfer WHALE from pair to pair
    Note over W: records the PAIR as the provider
    A->>P: mint(attacker): LP goes to the attacker
    A->>W: transfer(self, 0) — trigger settle
    W->>H: notifyCredit(pair)
    Note over H: pair gets 10,434,499 hWHALE<br/>its start point is still 0
    A->>H: transferFrom(pair, DEAD, 0)
    H->>W: pay the pair since launch
    W->>P: mint 293,639 WHALE into the pair
    end

    rect rgb(200,230,201)
    Note over A,P: Drain + repay
    A->>P: swap ~294,529 WHALE → 20,632,911 USDT
    A->>V: repay 34,075,340 USDT
    A->>M: repay 7,772,960 USDT
    end
    Note over A: Net +3,460.42 USDT
```

### Pool state evolution

```mermaid
flowchart TD
    S0["Stage 0 · Initial<br/>USDT 3,496 | WHALE 958.5<br/>LP TS 1,827"]
    S1["Stage 1 · After buy #1 + addLp #1 + flushPol<br/>USDT ~5,777 | WHALE ~946.8<br/>LP TS ~2,280"]
    S2["Stage 2 · After buy #2<br/>USDT 15,005,778 | WHALE 0.365"]
    S3["Stage 3 · After addLp #2 + settle<br/>USDT 20,632,945 | WHALE 0.489<br/>the PAIR gets 10.43M hWHALE"]
    S4["Stage 4 · After harvest<br/>USDT 20,632,945 | WHALE 294,529<br/>293,639 WHALE minted INTO pair (no USDT in)"]
    S5["Stage 5 · After final dump<br/>USDT 34.35 | WHALE 294,529<br/>USDT reserve drained out"]

    S0 -->|"buy #1 + addLp #1 + flushPol"| S1
    S1 -->|"15M USDT buy"| S2
    S2 -->|"addLp #2 → mint + settle"| S3
    S3 -->|"harvest the pair"| S4
    S4 -->|"swap WHALE → USDT"| S5

    style S2 fill:#fff3e0,stroke:#ef6c00
    style S3 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S5 fill:#c8e6c9,stroke:#2e7d32
```

### How the pair became a miner

```mermaid
flowchart TD
    A["attacker sends WHALE + USDT to the pair<br/>recorded provider: attacker"] --> B["pair.skim(pair)<br/>the pair sends WHALE to itself"]
    B --> C["recorded provider: the PAIR"]
    C --> D["pair.mint(attacker)<br/>LP tokens go to the attacker"]
    D --> E["settle: 10,434,499 hWHALE<br/>credited to the PAIR"]
    E --> F["transferFrom(pair, DEAD, 0)<br/>harvests the pair"]
    F --> G["reward = hashrate x (accumulator - 0)<br/>start point was never set"]
    G --> H(["293,639 WHALE minted into the pool"])

    style C fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Why each magic number

- **`flashAmount = 7,772,960,679,833,989,887,601,242` (~7,772,960 USDT)**
  ([WHALE_exp.sol:95](test/WHALE_exp.sol#L95)) — the Moolah USDT flash size;
  combined with the Infinity-Vault take it supplies enough USDT to (a) push the
  pair's USDT reserve to ~20.6M at the second mint and (b) be reclaimed in full
  by the final swap. Visible at [output.txt:1616](output.txt).
- **Infinity-Vault take = `34,075,340,755,694,371,315,360,124`**
  ([output.txt:1630](output.txt)) — the entire USDT balance sitting in the
  Pancake Infinity Vault (`infinityVaultDebt = usdt.balanceOf(vault)`,
  [WHALE_exp.sol:158](test/WHALE_exp.sol#L158)); a zero-cost intra-tx loan
  repaid via `sync`+`transfer`+`settle` ([output.txt:2217-2230](output.txt)).
- **`firstBuyUsdt = 1000 ether`** ([WHALE_exp.sol:173](test/WHALE_exp.sol#L173))
  — small priming buy to make WHALE scarce and seed the first LP add.
- **`firstLpUsdt = 1,282,802,761,974,940,717,135`**
  ([WHALE_exp.sol:181](test/WHALE_exp.sol#L181)) — the USDT leg of LP add #1,
  sized to the post-buy ratio so `pair.mint` accepts it ([output.txt:1747](output.txt)).
- **`largeBuyUsdt = 15,000,000 ether`** ([WHALE_exp.sol:196](test/WHALE_exp.sol#L196)): makes the pool hold 15M USDT
  ([output.txt:1965](output.txt)), so that the next liquidity add is worth a lot of USDT and earns a large credit.
- **`whaleRecycle` and `secondLpUsdt`** ([WHALE_exp.sol:201-206](test/WHALE_exp.sol#L201-L206)): the second liquidity add,
  3/8 of the pool. It decides how many LP tokens, and so how much hashrate, are created.
- **`pair.skim(WHALE_USDT_PAIR)`** ([WHALE_exp.sol:207](test/WHALE_exp.sol#L207)): the key call. It changes the recorded
  provider from the attacker to the pair ([output.txt:2016](output.txt)).
- **`whale.transfer(address(this), 0)` and `hashrate.transferFrom(pair, DEAD, 0)`**
  ([WHALE_exp.sol:209-210](test/WHALE_exp.sol#L209-L210)): two transfers of nothing. The first gives the pair its credit,
  and the second pays its rewards ([output.txt:2111-2118](output.txt)).
- **`finalWhaleIn = pairWhaleBalance − whaleReserve`**
  ([WHALE_exp.sol:216](test/WHALE_exp.sol#L216)) — sells exactly the WHALE the
  pool received above its cached reserve (the minted emission), pulling out
  20,632,911 USDT ([output.txt:2201](output.txt)).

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

**Never stage the pair itself as the LP source.** `_stagePending()` (Layer 8c) now returns before
writing the Method-B stage when the WHALE transfer comes from the pair. WHALE's bootstrap staging
(Layer 3) already has this rule (`if (to == pair && from != pair) lastTransfer = from;`); the
patch applies it to the post-bootstrap stage too. Nothing else changes: same storage layout, same
external interface, same `usdtBalance` handed to Layer 9.

```diff
     ) internal returns (uint256 usdtBalance) {
         usdtBalance = USDT.balanceOf(pair);
+        // The pair is never an LP source (`pair.skim(pair)` moves WHALE pair -> pair).
+        // Layer 8 skips the pair, so WHALE never syncs its hashrate `userIndex`: crediting
+        // it would back-pay the whole static accumulator on its first harvest.
+        if (from == pair) return usdtBalance;
 
         // Compute `expectedLp` BEFORE writing any stage. Both Router and non-Router
```

**Why it stops the exploit.** The payout does not come from the attacker's own hashrate. In the
vulnerable run, `pair.skim(WHALE_USDT_PAIR)` ([WHALE_exp.sol:207](test/WHALE_exp.sol#L207)) moves
the pair's excess WHALE from the pair to the pair. That transfer runs `_stagePending()` with
`from == pair` and sets `lastTransfer = pair`. The settle that follows credits the **pair** with the
10,434,499 hWHALE of the attacker's LP mint. WHALE's Layer 8 never harvests for the pair ("pair
holds no hashrate by construction"), so the pair's `userIndex` in `WHALEHashrate` was never synced.
The forced harvest (`hashrate.transferFrom(pair, DEAD, 0)`) then pays that hashrate times the
whole static accumulator (`staticAccPerShare`; the pair's index is still 0): 293,639 WHALE minted
into the pair, which the attacker swaps out. With
the fix the skim does not touch the stage, which still names the attacker's contract. The settle
credits that contract, whose index is current, so the hashrate earns nothing in the same block.
The pair holds no hashrate and the harvest mints nothing. The final swap returns
20,621,583 USDT (11,328 less than before). The attacker repays the Infinity Vault but is 7,867 USDT
short of Moolah's 7,772,960 USDT pull, so the transaction reverts with `transferFrom reverted`. The
pair keeps its 3,496 USDT.

**Provenance.** Derived. No post-mortem with a fix and no patched WHALE redeploy were found: the
only public analysis is the audit_911 X post, and web searches turned up nothing else. `notifyCredit()` values LP at
the post-mint spot USDT reserve. That valuation sets the size of the credit, but it does not by
itself pay anything out in the same transaction. The instant payout comes from the hashrate going
to the pair (via the self-skim) and the pair's never-synced reward index. The patch removes that
cause. The spot-reserve valuation, which the WHALE source documents as an accepted trade-off, is
left as is, and this patch does not close the harm it causes. The attacker's own contract still
receives the inflated 10,434,499 hWHALE. Hashrate is a stored balance: `notifyCredit()` mints it
once, and it only goes down when LP is removed (`notifyDebit()`) or the hashrate is transferred. It
is never re-valued when the USDT reserve returns to normal, and the exploit never burns its LP. In
the patched run the transaction reverts only because the attacker is 7,867 USDT short of repaying
Moolah. An attacker who covers that shortfall with their own funds completes the same transaction
and keeps the hashrate: about 99.9% of all hashrate (the total was about 11,626 hWHALE before the
credit). That share collects most of the future mining emission that would go to honest LPs. This
patch removes the instant drain of the accumulated emission (the 293,639 WHALE back-pay); it does
not stop that slower dilution. Remediation item 4 above (an average price over time) is needed
to close it.

**Verified with Foundry.** The patched source ([patch/src/src/WHALE.sol](patch/src/src/WHALE.sol))
is compiled with the on-chain contract's compiler settings (solc 0.8.35, via-IR, 1000 runs,
cancun), immutables carried over, and etched over the live `WHALE` at the fork block
([patch/runtime/](patch/runtime/0xabc79b7c5a0f1fe0ac55fcb7e659d5817e530123.hex)).
[test/WHALE_patch.sol](test/WHALE_patch.sol) runs the PoC's own `WHALEExploit` against both
versions:

```bash
_shared/run_poc.sh 2026-06-WHALE_exp --match-path test/WHALE_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: attacker +3,460.42 USDT, pair credited 10,434,499 hWHALE, pair loses 3,461.93 USDT |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `transferFrom reverted`; pair keeps 3,496.29 USDT and its WHALE, pair hashrate 0, no hashrate minted, attacker gains nothing |
| `test_patched_skimToPairDoesNotStagePair` (the fixed path) | PASS: after an honest WHALE transfer stages bob, `pair.skim(pair)` leaves `lastTransfer == bob` |
| `test_patched_addLiquidityEarnsHashrate` (functionality) | PASS: a USDT-first liquidity add gets 206.51 LP, matching `registeredLp`, 925.92 hWHALE (2 × LP share of the USDT reserve), and mines 0.652 WHALE after one day |

The test deploys the exploit with CREATE2 because `anvil_state.json` already has code at the test
contract's first CREATE address. For the same reason the PoC's own `testExploit` fails with
`CreateCollision` before the attack starts, with or without this patch. The functionality test adds liquidity by direct
transfers and `pair.mint` because the fork state has no PancakeFactory `getPair` entry for the
Router to use.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `WHALE`. "Go to the fix" stops on the new guard in `_stagePending()`,
inside the WHALE transfer that `pair.skim` triggers, where it returns before staging the pair.

---

## How to reproduce

The PoC runs **offline** against a local anvil fork served from the project's
`anvil_state.json` (the test's `createSelectFork` points at a `127.0.0.1` anvil
port, [WHALE_exp.sol:80](test/WHALE_exp.sol#L80)):

```bash
_shared/run_poc.sh 2026-06-WHALE_exp --mt testExploit -vvvvv
```

- Fork: BSC mainnet state at block **104,744,230**, pinned in `anvil_state.json`.
  No public RPC is contacted; the harness boots anvil with the snapshot and the
  test forks the local endpoint. `foundry.toml` sets `evm_version = 'cancun'`.
- The exploit logic is deployed fresh in `setUp`/`testExploit`; the attacker EOA
  starts with only 0.001 USDT ([output.txt:1595](output.txt)) and all working
  capital is flash-borrowed.
- Result: `[PASS] testExploit()` with a final attacker USDT balance of 3,460.42.

Expected tail (from [output.txt:1562-1567](output.txt) and
[output.txt:2277](output.txt)):

```
Ran 1 test for test/WHALE_exp.sol:ContractTest
[PASS] testExploit() (gas: 3348785)
Logs:
  Attacker Before exploit USDT Balance: 0.001000000000000000
  Attacker Final USDT Balance: 3460.421106798498015407
  Attacker After exploit USDT Balance: 3460.421106798498015407

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 25.18s (24.03s CPU time)
```

---

*Reference: audit_911 — https://x.com/audit_911/status/2067451654694412720 (WHALE, BSC, ~$3.46K).*

# DIP Exploit — A Missing `return` Runs Router Transfers Twice → Pool's DIP Reserve Falls to 1 Wei

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/accounting/double-count · vuln/defi/pair-reserve-desync

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [contracts_flatten_nexus_dip.sol](sources/DIP_6C60bf/contracts_flatten_nexus_dip.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~**111,097.59 USDC** (PoC header); the trace asserts **111,102.04 USDC** profit taken from the AIC/DIP pair's liquidity and sold for USDC ([output.txt:8](output.txt), [output.txt:258](output.txt)) |
| **Vulnerable contract** | `DIP` token — [`0x6C60bf5DB0670ae94489d3DdE2c60f271625dB50`](https://bscscan.com/address/0x6c60bf5db0670ae94489d3dde2c60f271625db50#code) |
| **Victim pool** | AIC/DIP PancakeV2 pair — [`0xF7D8267D01D1104Da2Dd30828aA9C0E1647919ef`](https://bscscan.com/address/0xF7D8267D01D1104Da2Dd30828aA9C0E1647919ef) |
| **Flash-loan source** | AIC/NEX PancakeV2 pair — [`0xF8331a897C5F32B57EAb394af8ADF0D00003CAE1`](https://bscscan.com/address/0xF8331a897C5F32B57EAb394af8ADF0D00003CAE1) (`swap` flash callback) |
| **Attacker EOA** | [`0x0d4024Cd27538350a911D9B7eE90811fa4875ba3`](https://bscscan.com/address/0x0d4024cd27538350a911d9b7ee90811fa4875ba3) |
| **Attacker contract** | [`0xddef10a85a5c67a9af8398d297aa51f8716383c7`](https://bscscan.com/address/0xddef10a85a5c67a9af8398d297aa51f8716383c7) (open-source) |
| **Attack tx** | [`0x1c09395848a87069c9d6ddbe5adc6249510aba7a2a83479a74b4280cafb5fb29`](https://bscscan.com/tx/0x1c09395848a87069c9d6ddbe5adc6249510aba7a2a83479a74b4280cafb5fb29) |
| **Chain / block / date** | BSC / fork block 104,598,278 / June 2026 |
| **Compiler / optimizer** | Solidity v0.8.18+commit.87f61d96, optimizer **enabled**, **200 runs** (from [_meta.json](sources/DIP_6C60bf/_meta.json)) |
| **Bug class** | Missing `return`: a transfer to or from the PancakeSwap router moves the amount twice |

---

## TL;DR

DIP moved tokens twice whenever the PancakeSwap router was the sender or the receiver, because one `return` was missing. The attacker made the DIP/AIC pool send tokens to the router. The pool lost twice what it should have and was left with almost no DIP, so its price became absurd. The attacker then bought all the pool's AIC and turned it into 111,102 USDC.

The bug is in [`_transfer`](sources/DIP_6C60bf/contracts_flatten_nexus_dip.sol#L1702-L1732). The router branch
calls `super._transfer` and then continues to the end of the function, where `super._transfer` runs again.

1. The attacker borrows 19,000,000 AIC from another pair in a flash swap and buys 17,564,898 DIP. The AIC/DIP pair now
   holds 9,302,755 DIP ([output.txt:96](output.txt)).
2. They send DIP straight to the pair, sized so that exactly **the pair's balance minus 1 wei** arrives after the 6%
   sell fee ([output.txt:108-110](output.txt)). The pair now holds twice its recorded reserve, less 1 wei.
3. They call `skim(router)`. This tells the pair to send its extra 9,302,755 DIP to the router. The token moves that
   amount **twice** ([output.txt:124-126](output.txt)), and the pair is left with **1 wei** of DIP.
4. `sync()` makes the pair record that balance. It now has 29,037,659 AIC against 1 wei of DIP
   ([output.txt:137](output.txt)).
5. The attacker sells their other 7,668,351 DIP and receives all the AIC. They repay the flash swap and sell the
   remaining 9,990,040 AIC for **111,102.04 USDC** ([output.txt:258](output.txt)).

---

## Background — what DIP does

`DIP` ([source](sources/DIP_6C60bf/contracts_flatten_nexus_dip.sol)) is a 1,000,000,000-supply
18-decimal ERC20 (minted in the constructor,
[:1672-1673](sources/DIP_6C60bf/contracts_flatten_nexus_dip.sol#L1672-L1673)) deployed in the
"nexus" product family alongside `AIC`. Its only custom logic is in `_transfer`:

- It registers its PancakeSwap **AIC pair** as an automated-market-maker pair at construction
  ([:1665-1667](sources/DIP_6C60bf/contracts_flatten_nexus_dip.sol#L1665-L1667)).
- Its overridden `_transfer` ([:1702-1732](sources/DIP_6C60bf/contracts_flatten_nexus_dip.sol#L1702-L1732))
  applies `sellFee = 6` (6%) to "sell" transfers — i.e. transfers whose `to` is a registered pair —
  routing the fee to `feeAddress` and forwarding only the remainder to the pair.
- If the router is the sender or receiver (`from == router || to == router`), a separate branch is meant to move the
  tokens without a fee. An ordinary sale does **not** use this branch: the router calls `transferFrom(user, pair)`, so
  the sender is the user and the receiver is the pair.

The owner can tune the fee with `setFee` (capped at 50%,
[:1692-1695](sources/DIP_6C60bf/contracts_flatten_nexus_dip.sol#L1692-L1695)) and the recipient with
`setFeeAddress` ([:1697-1700](sources/DIP_6C60bf/contracts_flatten_nexus_dip.sol#L1697-L1700)).

On-chain parameters at the fork block (read from the trace):

| Parameter | Value | Source |
|---|---|---|
| `sellFee` | **6** (= 6%) | [:1651](sources/DIP_6C60bf/contracts_flatten_nexus_dip.sol#L1651) |
| `feeAddress` (observed) | `0x4D202ddD3d7960e99D3d457caE7eBfEa04D45359` | [output.txt:109](output.txt) |
| AIC/DIP pair `reserve0` (AIC) before swap | 10,037,659,001,700,876,485,423,256 (~10,037,659 AIC) | [output.txt:82](output.txt) |
| AIC/DIP pair `reserve1` (DIP) before swap | 26,867,652,484,527,719,810,575,915 (~26,867,652 DIP) | [output.txt:82](output.txt) |
| PancakeSwap swap fee | 0.25% (`9975/10000`) | PoC constants ([test/DIP_exp.sol:86-87](test/DIP_exp.sol#L86-L87)) |

The AIC/DIP pair's `token0 = AIC`, `token1 = DIP`, so `reserve0 = AIC`, `reserve1 = DIP`
(consistent with the `getReserves` ordering at [output.txt:82](output.txt) and
[output.txt:162](output.txt)).

---

## The vulnerable code

### 1. The router branch has no `return` (the bug)

```solidity
function _transfer(address from, address to, uint256 amount) internal override {
    require(from != address(0), "ERC20: transfer from the zero address");
    require(to != address(0), "ERC20: transfer to the zero address");

    if(amount == 0) {
        super._transfer(from, to, 0);
        return;                                          // this early exit has a return...
    }

    bool isSell = automatedMarketMakerPairs[to];
    bool isRouter = (from == uniswapV2Router || to == uniswapV2Router);

    if (isRouter){
        super._transfer(from, to, amount);               // ⚠️ ...this one doesn't
    } else if (isSell){
        uint256 feeAmt = amount.mul(sellFee).div(100);   // 6% sell fee
        amount = amount.sub(feeAmt);
        if (feeAmt > 0){
            super._transfer(from, feeAddress, feeAmt);
        }
    }

    super._transfer(from, to, amount);                   // ⚠️ router transfers reach this line too
}
```
([contracts_flatten_nexus_dip.sol:1702-1732](sources/DIP_6C60bf/contracts_flatten_nexus_dip.sol#L1702-L1732))

For a normal transfer or a sale, the last line is the only one that moves the main amount. For a router transfer, the
amount moves in the branch and again at the end. The sender loses `2 × amount`, and the router receives `2 × amount`.

### 2. Making the pair send tokens to the router

An ordinary user who sent DIP to the router would lose double. The attacker wanted the **pair** to be that sender.
PancakeSwap's `skim(to)` does this: anyone can call it, and it makes the pair send its extra tokens to any address.
`skim(router)` therefore produces a transfer from the pair to the router.

`skim()` and `sync()` are standard functions and work as designed. `skim()` asked for one transfer of 9,302,755 DIP. The
trace shows two `Transfer` events for that single call ([output.txt:124-126](output.txt)).

---

## Root cause — why it was possible

**A router transfer debits the sender twice, and the sender can be the pool.** One missing `return` lets anyone destroy
the match between the pool's tokens and its price.

The attacker chose the numbers so that the double debit leaves exactly 1 wei:

| AIC/DIP pair | DIP |
|---|---:|
| Recorded reserve `R` | 9,302,754.56 |
| Attacker's direct deposit, after the 6% fee | `R` − 1 wei |
| Balance before `skim` | `2R` − 1 wei = 18,605,509.12 |
| `skim` asks for the extra | `R` − 1 wei |
| First move | leaves `R` |
| **Second move** | **leaves 1 wei** |

With a single move, the pair would keep exactly its recorded reserve, and `sync()` would change nothing.

The 6% sell fee is not part of the bug. It only affects the size of the deposit: the attacker sends a bit more so that
the right amount arrives. The attack would work the same way with a fee of 0.

---

## Preconditions

- **The pair can be made to send DIP to the router.** `skim(router)` does this, and anyone can call it.
- **The attacker can add DIP to the pair**, so that `skim` has something to send. A plain `transfer` is enough.
- **A flash-loan source for AIC.** The AIC/NEX pair's `swap()` supplies 19,000,000 AIC against a
  `pancakeCall` callback ([output.txt:55](output.txt), [test/DIP_exp.sol:99](test/DIP_exp.sol#L99));
  fully repaid intra-transaction, so no working capital is required.
- No special role and no money of the attacker's own is needed.

---

## Attack walkthrough (with on-chain numbers from the trace)

The AIC/DIP pair has `token0 = AIC` (`reserve0`) and `token1 = DIP` (`reserve1`). All figures are taken
directly from the `Swap` / `Sync` / `Transfer` events, `getReserves` returns, and `balanceOf` static
calls in [output.txt](output.txt). Amounts are raw 18-decimal wei; human approximations in parentheses.

| # | Step | AIC reserve (r0) | DIP reserve (r1) | Effect |
|---|------|-----------------:|-----------------:|--------|
| 0 | **Initial** AIC/DIP pair (getReserves @ [output.txt:82](output.txt)) | 10,037,659,001,700,876,485,423,256 (~10,037,659) | 26,867,652,484,527,719,810,575,915 (~26,867,652) | Honest pool. |
| 1 | **Flash swap** 19,000,000 AIC borrowed from AIC/NEX pair ([output.txt:55-57](output.txt)) | — | — | Attacker holds 19,000,000 AIC, owes ~19,047,619 AIC back. |
| 2 | **Swap AIC→DIP** via router: 19,000,000 AIC in → 17,564,897,925,642,142,489,089,334 (~17,564,898) DIP out ([output.txt:97](output.txt)); Sync @ [output.txt:96](output.txt) | 29,037,659,001,700,876,485,423,256 (~29,037,659) | 9,302,754,558,885,577,321,486,581 (~9,302,755) | Pair loaded with AIC; DIP reserve shrunk ~65%. |
| 3 | **Direct `transfer`** 9,896,547,403,069,763,107,964,446 (~9,896,547) DIP to the pair ([output.txt:108](output.txt)); 6% fee 593,792,844,184,185,786,477,866 (~593,793) → feeAddress ([output.txt:109](output.txt)); 9,302,754,558,885,577,321,486,580 (~9,302,755, 94%) → pair ([output.txt:110](output.txt)) | 29,037,659 (cached, unchanged) | 9,302,755 (cached, unchanged) | Pair *balance* now 18,605,509,117,771,154,642,973,161 (~18,605,509) DIP ([output.txt:123](output.txt)); reserves not yet updated. |
| 4 | **`skim(router)`** asks for one DIP transfer of 9,302,754,558,885,577,321,486,580 to the router. **DIP executes it twice** ([output.txt:124-126](output.txt)); AIC surplus = 0 ([output.txt:119-120](output.txt)) | 29,037,659 (cached) | 9,302,755 (cached) | Pair DIP balance drops from 18,605,509 to **1 wei**. |
| 5 | **`sync()`** re-anchors reserves to the residual balance ([output.txt:132-137](output.txt)); pair DIP balance read = **1** ([output.txt:136](output.txt)) | 29,037,659,001,700,876,485,423,256 (~29,037,659) | **1 wei** | The pair accepts the loss: DIP reserve = 1 wei, AIC reserve full. |
| 6 | **Swap DIP→AIC** via router: 7,668,350,522,572,379,381,124,888 (~7,668,351) DIP in (net 7,208,249,491,218,036,618,257,395 after 6% fee, [output.txt:152](output.txt)) → 29,037,659,001,700,876,485,423,251 (~29,037,659) AIC out ([output.txt:177](output.txt)); Sync @ [output.txt:176](output.txt) | **5 wei** | 7,208,249,491,218,036,618,257,396 (~7,208,249) | AIC side drained to dust. |
| 7 | **Repay flash swap**: transfer 19,047,619,047,619,047,619,047,620 (~19,047,619) AIC back to AIC/NEX pair ([output.txt:184](output.txt)) | — | — | Flash loan (19,000,000 AIC + 0.25% fee + 1 wei) repaid. |
| 8 | **Convert residual AIC→USDC**: 9,990,039,954,081,828,866,375,631 (~9,990,040) AIC in ([output.txt:209](output.txt)) → 111,102,040,333,740,421,272,058 (~111,102) USDC out to attacker ([output.txt:242](output.txt)) | — | — | Profit realized in USDC. |

After step 5, the pair holds 29,037,659 AIC against a 1-wei DIP reserve, so the marginal price of DIP
is astronomically high — a few million DIP buys out the entire AIC reserve. The attacker keeps the AIC
left over after repaying the flash swap (~9,990,040 AIC) and sells it for USDC.

### Profit / loss accounting (USDC, raw wei)

| Item | Amount (wei) | ~Human |
|---|---:|---:|
| Attacker USDC before exploit | 0 | 0 ([output.txt:7](output.txt)) |
| Attacker USDC after exploit | 111,102,040,333,740,421,272,058 | ~111,102.04 ([output.txt:8](output.txt)) |
| **Net profit (asserted in PoC `assertGt` > 100,000 ether)** | **111,102,040,333,740,421,272,058** | **~111,102.04** ([output.txt:258-259](output.txt)) |
| PoC `@KeyInfo` headline loss | — | **~111,097.59 USDC** ([test/DIP_exp.sol:6](test/DIP_exp.sol#L6)) |

The two figures differ slightly: the PoC `@KeyInfo` header records the *real on-chain* loss
(~111,097.59 USDC), while this local fork reproduction realizes ~111,102.04 USDC against the pinned
state at block 104,598,278. The PoC asserts only that the profit exceeds `100,000 ether`
([test/DIP_exp.sol:80](test/DIP_exp.sol#L80)), which it does.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker (Exploit Helper)"
    participant FN as "AIC/NEX Pair (flash)"
    participant R as "PancakeRouter"
    participant P as "AIC/DIP Pair (victim)"
    participant T as "DIP token"
    participant U as "AIC/USDC Pair"

    Note over P: Initial reserves<br/>10,037,659 AIC / 26,867,652 DIP

    rect rgb(255,243,224)
    Note over A,FN: Step 1 — flash-swap AIC
    A->>FN: swap(19,000,000 AIC out, pancakeCall)
    FN-->>A: 19,000,000 AIC (repay in callback)
    end

    rect rgb(227,242,253)
    Note over A,T: Step 2 — buy DIP, shrink DIP reserve
    A->>R: swapExactTokens(19,000,000 AIC → DIP)
    R->>P: swap()
    P-->>A: 17,564,898 DIP
    Note over P: 29,037,659 AIC / 9,302,755 DIP
    end

    rect rgb(255,235,238)
    Note over A,T: Step 3 — double the pair's DIP, then make it pay twice
    A->>T: transfer(pair, 9,896,547 DIP)  [direct, not router]
    T-->>P: 9,302,755 DIP arrives (after a 6% fee)
    A->>P: skim(router)
    P->>T: transfer(router, 9,302,755 DIP)
    T->>R: 9,302,755 DIP (router branch)
    T->>R: 9,302,755 DIP again (no return)
    A->>P: sync()
    Note over P: 29,037,659 AIC / 1 wei DIP
    end

    rect rgb(243,229,245)
    Note over A,T: Step 4 — drain AIC
    A->>R: swapExactTokens(7,668,351 DIP → AIC)
    R->>P: swap()
    P-->>A: 29,037,659 AIC
    Note over P: 5 wei AIC / 7,208,249 DIP (drained)
    end

    A->>FN: transfer 19,047,619 AIC (repay flash + fee)
    A->>U: swap residual 9,990,040 AIC → 111,102 USDC
    Note over A: Net +111,102 USDC
```

### Pool state evolution (AIC/DIP pair)

```mermaid
flowchart TD
    S0["Stage 0 · Initial<br/>AIC 10,037,659 | DIP 26,867,652<br/>honest pool"]
    S1["Stage 1 · After AIC→DIP swap<br/>AIC 29,037,659 | DIP 9,302,755<br/>(+19M AIC in, -17.56M DIP out)"]
    S2["Stage 2 · After direct DIP transfer<br/>cached reserves unchanged<br/>pair DIP BALANCE = 18,605,509"]
    S3["Stage 3 · After skim(router) + sync<br/>AIC 29,037,659 | DIP 1 wei<br/>⚠️ the transfer ran twice"]
    S4["Stage 4 · After DIP→AIC drain<br/>AIC 5 wei | DIP 7,208,249<br/>AIC side emptied"]

    S0 -->|"buy DIP (router swap)"| S1
    S1 -->|"send DIP to the pair"| S2
    S2 -->|"skim(router) pays twice,<br/>then sync"| S3
    S3 -->|"sell DIP, pull all AIC"| S4

    style S3 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S4 fill:#c8e6c9,stroke:#2e7d32
```

### The flaw inside `DIP._transfer`

```mermaid
flowchart TD
    Start(["_transfer(from, to, amount)"]) --> R{"is the router the<br/>sender or receiver?"}
    R -- "yes" --> M1["super._transfer(amount)<br/>first move"]
    R -- "no" --> S{"is it a sale?"}
    S -- "yes" --> Fee["take the 6% fee"]
    S -- "no" --> Last
    Fee --> Last["super._transfer(amount)"]
    M1 -->|"no return here"| Last
    Last --> End(["router transfers moved the amount twice"])

    style M1 fill:#fff3e0,stroke:#ef6c00
    style Last fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style End fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

### The pool before and after `skim` and `sync`

```mermaid
flowchart LR
    subgraph Before["After AIC→DIP swap (Stage 1)"]
        B["reserveAIC = 29,037,659<br/>reserveDIP = 9,302,755<br/>k ≈ 2.70e50 (raw wei²)"]
    end
    subgraph After["After skim + sync (Stage 3)"]
        Aa["reserveAIC = 29,037,659 (unchanged)<br/>reserveDIP = 1 wei<br/>k ≈ 2.90e25 (raw wei², collapsed)"]
    end
    Before -->|"DIP reserve forced to 1 wei,<br/>0 AIC removed"| After
    Aa -->|"sell 7.67M DIP into<br/>the DIP-empty pool"| Drain(["Attacker buys nearly the<br/>entire AIC reserve<br/>(29,037,659 AIC out)"])

    style Aa fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Drain fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **`FLASH_AIC_AMOUNT = 19,000,000 ether`** ([test/DIP_exp.sol:85](test/DIP_exp.sol#L85)): the AIC
  flash-swapped from the AIC/NEX pair. Sized large enough that the AIC→DIP swap (step 2) meaningfully
  shrinks the DIP reserve and loads the pair with AIC, so the later DIP→AIC drain returns a large AIC
  surplus. Fully repaid intra-tx.
- **`PANCAKE_FEE_DENOMINATOR = 10_000`, `PANCAKE_FEE_ADJUSTED = 9_975`**
  ([test/DIP_exp.sol:86-87](test/DIP_exp.sol#L86-L87)): PancakeSwap's 0.25% swap fee. Used to gross up
  the flash-loan repayment: `flashRepayment = amount0 * 10000 / 9975 + 1 = 19,047,619,047,619,047,619,047,620`
  AIC ([test/DIP_exp.sol:125](test/DIP_exp.sol#L125), [output.txt:184](output.txt)) — the borrowed
  19,000,000 AIC plus the pair's fee, plus 1 wei to cover rounding.
- **`DIP_SELL_FEE = 6`, `DIP_FEE_DENOMINATOR = 100`**
  ([test/DIP_exp.sol:88-89](test/DIP_exp.sol#L88-L89)): mirror DIP's on-chain `sellFee = 6`. The PoC
  inverts the fee to size the direct deposit so that exactly `(pairBalance − 1)` DIP lands in the pair:
  `dipInput = (dipPairBalance − 1) * 100 / (100 − 6)`
  ([test/DIP_exp.sol:117-118](test/DIP_exp.sol#L117-L118)). Subtracting 1 keeps the post-skim/sync DIP
  reserve nonzero (1 wei) so the router can still quote the next swap
  ([test/DIP_exp.sol:116](test/DIP_exp.sol#L116)).
- **`skim(PANCAKE_ROUTER)` then `sync()`** ([test/DIP_exp.sol:120-121](test/DIP_exp.sol#L120-L121)): the receiver has to
  be the router, because only router transfers run twice. `sync()` then makes the pair record the 1 wei it has left
  ([output.txt:137](output.txt)).

---

## Remediation

1. **Return after the router transfer.** One line fixes the bug.
2. **Move the main amount in one place.** If branches only calculate the fee, and `super._transfer(from, to, amount)`
   appears once at the end, a forgotten `return` can't move tokens twice.
3. **Test each branch with exact balances.** For every kind of transfer, check that the sender loses exactly `amount` and
   that the receiver and the fee address together gain exactly `amount`. A single test with the router as receiver would
   have failed.
4. **Ask whether the special case is needed.** Ordinary PancakeSwap trades never used the router branch for a sale. Code
   without a clear purpose is easy to get wrong and rarely tested.

---

## Fix

**Return after the router transfer so it is not executed twice.** In `DIP._transfer()` the
`isRouter` branch calls `super._transfer(from, to, amount)` and then falls through to the same
call at the end of the function, so every transfer from or to the Pancake router moves `amount`
twice. The patch adds the missing `return;` after the router transfer. Nothing else changes: the
6% sell fee, the storage layout and the external interface are as before.

```diff
         if (isRouter){
             super._transfer(from, to, amount);
+            return;
         } else if (isSell){
             uint256 feeAmt = amount.mul(sellFee).div(100);
             amount = amount.sub(feeAmt);
```

**Why it stops the exploit.** The key step is `skim(router)`: the pair pays its surplus DIP to the
router, which is a router transfer. On the original code that transfer debits the pair twice
(the trace shows two `Transfer` events of 9,302,754.56 DIP each for one `transfer` call), so a
pair holding 18,605,509.12 DIP is left with 1 wei and `sync()` makes that the reserve. On the
patched code the router transfer runs once and returns: the pair keeps 9,302,754.56 DIP, exactly
its reserve, and `sync()` changes nothing. Selling the attacker's 7,668,350.52 DIP into the intact
pool returns only 12,659,165.94 AIC, short of the 19,047,619.05 AIC flash-swap repayment, so the
AIC transfer reverts with `ERC20: transfer amount exceeds balance` and the whole attack unwinds.
The pair keeps its 10,037,659.00 AIC and 26,867,652.48 DIP; the attacker gets no USDC.

**Provenance.** SlowMist's incident alert, as reported by
[GNcrypto](https://www.gncrypto.news/news/missing-return-attacker-drain-111098-dip-token/) and
[Crypto Times](https://www.cryptotimes.io/2026/06/17/dip-token-bug-drains-111k-from-pancakeswap-pool/),
names the cause: a missing `return` in the router branch of `_transfer()`, so router transfers run
twice, and the attacker used `skim(router)` to trigger the double transfer and `sync()` to push the
DIP reserve down. No fix commit or patched redeploy of DIP was found; the one-line code fix is ours,
taken from that diagnosis. The 6% fee on
a direct transfer into the pair works as designed (it only lets the attacker size the pair's
balance precisely), and router-mediated sells are not exempt from it (the router's `transferFrom`
has the user as `from` and the pair as `to`, so the fee applies). The loss comes from the
duplicated router transfer.

**Verified with Foundry.** The patched source
([patch/src/contracts/flatten/nexus_dip.sol](patch/src/contracts/flatten/nexus_dip.sol)) is compiled
with the on-chain contract's exact compiler settings and etched over the live `DIP` at the fork
block ([patch/runtime/](patch/runtime/0x6c60bf5db0670ae94489d3dde2c60f271625db50.hex)).
[test/DIP_patch.sol](test/DIP_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2026-06-DIP_exp --match-path test/DIP_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: attacker profit 111,102.04 USDC; the pair's AIC reserve goes from 10,037,659.00 AIC to 5 wei |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ERC20: transfer amount exceeds balance`; pair reserves unchanged (10,037,659.00 AIC / 26,867,652.48 DIP); attacker gains no USDC |
| `test_patched_skimMovesSurplusOnce` (the attack's middle step) | PASS: a 1,000,000 DIP direct transfer lands 940,000 DIP; `skim(router)` moves exactly that once and `sync()` leaves the DIP reserve unchanged |
| `test_patched_routerTradingStillWorks` (functionality) | PASS: a router buy delivers DIP, a router sell is taxed 6%, and a transfer to the router debits the sender exactly once |

The PoC's own `testExploit` currently fails on this state before the attack starts (`CreateCollision`:
`anvil_state.json` already holds code at the test's first CREATE address), so the patch test deploys
the same `DipExploit` with CREATE2.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `DIP`. "Go to the fix" stops on the new `return` while `skim(router)`
pays out the surplus once; the walkthrough follows the attack to the failed flash-swap repayment.

---

## How to reproduce

The PoC runs **offline** against a local anvil fork served from the checked-in `anvil_state.json`; the
test's `createSelectFork` points at a local anvil port (`http://127.0.0.1:8546`) pinned to block
104,598,278 ([test/DIP_exp.sol:56-57](test/DIP_exp.sol#L56-L57)). The shared harness boots anvil from
that state and runs the test:

```bash
_shared/run_poc.sh 2026-06-DIP_exp --mt testExploit -vvvvv
```

- Chain: **BSC** (chainId 56) — explorer links resolve to bscscan.com.
- EVM: `foundry.toml` sets `evm_version = 'cancun'` ([foundry.toml:6](foundry.toml#L6)); the harness
  serves historical state from the local `anvil_state.json`, so no public archive RPC is required.
- Result: `[PASS] testExploit()` with `USDC profit: 111102.040333740421272058`.

Expected tail (from [output.txt:3-8](output.txt) and [output.txt:276](output.txt)):

```
Ran 1 test for test/DIP_exp.sol:ContractTest
[PASS] testExploit() (gas: 1388201)
Logs:
  Attacker Before exploit USDC Balance: 0.000000000000000000
  USDC profit: 111102.040333740421272058
  Attacker After exploit USDC Balance: 111102.040333740421272058

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 14.92s (13.62s CPU time)
```

---

*Reference: TenArmor alert — https://x.com/TenArmorAlert/status/2067059314519417163 (DIP, BSC, ~$111K).*

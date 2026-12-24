# Elephant Money (ElephantStatus) Exploit — Sandwich of the Public, Zero-Slippage `sweep()` Buyback

> **Vulnerability classes:** vuln/defi/sandwich-attack · vuln/access-control/missing-auth · vuln/defi/slippage

> One-line summary: An attacker flash-borrowed ~5.44M BUSD, bought WBNB with it to push up the WBNB price, then called Elephant Money's public `sweep()`, which spends Treasury BUSD on the same route with no minimum output, and sold the WBNB back for **~114,386 BUSD (~$114K)** profit.

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo does not whole-compile,
> so this PoC was extracted).
> Full verbose trace: [output.txt](output.txt).
> The vulnerable `sweep()` contract is **unverified** on BscScan; downloaded verified
> sources for the supporting contracts: [Treasury.sol](sources/Treasury_Cb5a02/Treasury.sol),
> [Elephant.sol](sources/Elephant_E283D0/Elephant.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~$114K** — 114,385.96 BUSD extracted (PoC). DeFiHackLabs header cites ~$165K total across the incident |
| **Vulnerable contract** | `ElephantStatus` (the `sweep()` contract) — [`0x8Cf0A553aB3896e4832ebCC519a7A60828AB5740`](https://bscscan.com/address/0x8Cf0A553aB3896e4832ebCC519a7A60828AB5740) (**unverified**) |
| **Funds source / victim** | Bankroll/Elephant `Treasury` — [`0xCb5a02BB3a38e92E591d323d6824586608cE8cE4`](https://bscscan.com/address/0xCb5a02BB3a38e92E591d323d6824586608cE8cE4) (holds the BUSD collateral that `sweep()` spends) |
| **Manipulated pool** | PancakeSwap **BUSD/WBNB** pair — [`0x58F876857a02D6762E0101bb5C46A8c1ED44Dc16`](https://bscscan.com/address/0x58F876857a02D6762E0101bb5C46A8c1ED44Dc16) (token0 = WBNB, token1 = BUSD) |
| **ELEPHANT token** | [`0xE283D0e3B8c102BAdF5E8166B73E02D96d92F688`](https://bscscan.com/address/0xE283D0e3B8c102BAdF5E8166B73E02D96d92F688) (reflection / fee-on-transfer, 5% tax + 5% liquidity) |
| **Attacker EOA** | [`0xbbcc139933d1580e7c40442e09263e90e6f1d66d`](https://bscscan.com/address/0xbbcc139933d1580e7c40442e09263e90e6f1d66d) |
| **Attacker contract** | [`0x69bd13f775505989883768ebd23d528c708d6bcf`](https://bscscan.com/address/0x69bd13f775505989883768ebd23d528c708d6bcf) |
| **Attack tx** | [`0xd423ae0e95e9d6c8a89dcfed243573867e4aad29ee99a9055728cbbe0a523439`](https://explorer.phalcon.xyz/tx/bsc/0xd423ae0e95e9d6c8a89dcfed243573867e4aad29ee99a9055728cbbe0a523439) |
| **Chain / block / date** | BSC / 34,114,760 / Dec 6, 2023 |
| **Compiler** | PoC: Solidity ^0.8.10 (EVM cancun). ELEPHANT token: v0.6.12, optimizer 200 runs |
| **Bug class** | Permissionless buyback with `amountOutMin = 0` → the caller can sandwich it |

---

## TL;DR

Elephant Money's `ElephantStatus` contract buys ELEPHANT back on the open market with BUSD from the
protocol `Treasury`. The buyback runs when someone calls `sweep()`, and **anyone** can call it. It swaps
along the route `BUSD → WBNB → ELEPHANT` with **`amountOutMin = 0`**, so it accepts any price.

That lets the caller put their own trades around the buyback. The attacker:

1. **Flash-borrows ~5.44M BUSD** from four PancakeSwap-V3 BUSD pairs at once.
2. **Buys WBNB with all of it** in the BUSD/WBNB pool. WBNB goes from about 233 to 716 BUSD there.
3. **Calls `sweep()`.** The protocol withdraws 193,615 BUSD from the Treasury and buys WBNB in the same
   pool at about **729 BUSD each**, more than three times the normal price. This pushes the WBNB price up
   further.
4. **Sells its WBNB back**, for 115,341 BUSD more than it paid.
5. **Repays the four flash loans + fees** and keeps the difference: **114,385.96 BUSD**.

The pool price does **not** decide how much `sweep()` spends. That amount depends only on the Treasury
balance and the time since the last sweep.

---

## Background — what Elephant Money does

Elephant Money is a Bankroll-Network-style "DeFi reserve" protocol on BSC. Relevant pieces:

- **`Treasury`** ([Treasury.sol](sources/Treasury_Cb5a02/Treasury.sol)) is a trivial vault: it holds
  a BEP20 (here BUSD) and exposes a single `withdraw(uint256)` that is gated by a `whitelist`
  ([Treasury.sol:198-200](sources/Treasury_Cb5a02/Treasury.sol#L198-L200)). The `ElephantStatus`
  sweep contract is whitelisted, so it can pull BUSD out at will.
- **`ELEPHANT`** ([Elephant.sol](sources/Elephant_E283D0/Elephant.sol)) is a reflection /
  fee-on-transfer token with a 5% reflection tax and a 5% liquidity fee
  ([Elephant.sol:927-931](sources/Elephant_E283D0/Elephant.sol#L927-L931)). This is why `sweep()`
  and the attacker both use `swapExactTokensForTokensSupportingFeeOnTransferTokens` for ELEPHANT legs.
- **`ElephantStatus.sweep()`** (the **unverified** contract `0x8Cf0A…`) is the buy-back/peg engine.
  Reconstructed from the on-chain trace, on each call it:
  1. reads how much BUSD the Treasury holds (`BUSD.balanceOf(Treasury)`),
  2. calculates the amount from the time that has passed: `balance * 50 / 100 / 86,400 * seconds since
     the last sweep`, i.e. 50% of the Treasury per day,
  3. `Treasury.withdraw(amountBUSD)` to fund itself,
  4. asks `PancakeRouter.getAmountsOut(...)` for quotes on its two possible routes, which only concern
     the choice of route,
  5. `swapExactTokensForTokensSupportingFeeOnTransferTokens(amountBUSD, 0, [BUSD, WBNB, ELEPHANT], …)`
     — a market buy of ELEPHANT **with no minimum output** (`amountOutMin = 0`),
  6. emits `Sweep(amountBUSD)`.

Two facts make this exploitable: **anyone can choose the moment** of the buyback, and the buyback
**accepts any price**.

---

## The vulnerable code

The `sweep()` contract itself is unverified, so its behaviour is read from its bytecode and the trace.
The supporting verified sources confirm the surrounding mechanics.

### 1. The Treasury pays whatever the (whitelisted) sweep contract asks for

```solidity
// sources/Treasury_Cb5a02/Treasury.sol:198-200
function withdraw(uint256 _amount) public onlyWhitelisted {
    require(token.transfer(_msgSender(), _amount));
}
```
[Treasury.sol:198-200](sources/Treasury_Cb5a02/Treasury.sol#L198-L200) — there is **no rate limit,
no price check, no cap**. Whatever amount `sweep()` decides to withdraw, it gets. In the attack the
sweep withdrew **193,615.31 BUSD** in one shot
([output.txt:156-163](output.txt#L156-L163)).

### 2. `sweep()` is public and swaps with no minimum output

Rebuilt from the executed bytecode and the trace ([output.txt:145-254](output.txt)); names are ours:

```solidity
function sweep() external {                                          // ⚠️ no caller check
    uint256 perSecond = BUSD.balanceOf(treasury) * dailyRate / 100 / 1 days;   // dailyRate = 50
    uint256 amount = perSecond * (block.timestamp - lastSweep);      // depends on time only
    if (amount > threshold) {
        treasury.withdraw(amount);
        BUSD.approve(pancakeRouter, amount);
        pancakeRouter.swapExactTokensForTokensSupportingFeeOnTransferTokens(
            amount,
            0,                                                       // ⚠️ amountOutMin: any price is fine
            [BUSD, WBNB, ELEPHANT],
            receiver, block.timestamp);
        lastSweep = block.timestamp;
    }
}
```

In the attack the Treasury held 679,697.00 BUSD and the last sweep was 49,223 seconds (13.7 hours) old:
679,697.00 × 50% ÷ 86,400 × 49,223 = **193,615.31 BUSD**, exactly the amount in the trace. The
attacker's trade in the pool had no influence on it.

What the attacker did influence is the price. For its 193,615.31 BUSD the protocol got **265.56 WBNB**.
In the untouched pool it would have got about **809 WBNB**.

### 3. ELEPHANT is fee-on-transfer (why the FoT swap variant is used)

```solidity
// sources/Elephant_E283D0/Elephant.sol:927-931
uint256 public _taxFee = 5;
uint256 private _previousTaxFee = _taxFee;
uint256 public _liquidityFee = 5;
uint256 private _previousLiquidityFee = _liquidityFee;
```
[Elephant.sol:927-931](sources/Elephant_E283D0/Elephant.sol#L927-L931). Not the bug itself, but it
shapes the route (`…SupportingFeeOnTransferTokens`) used by both `sweep()` and the attacker.

---

## Root cause — why it was possible

**`sweep()` is a large market order that anyone can trigger and that accepts any price.** Whoever
triggers it can trade just before and just after it in the same transaction, which is a sandwich
attack without any competition or risk.

1. **No minimum output.** The swap passes `amountOutMin = 0`. A minimum taken from a trusted price would
   have made the call revert when WBNB cost three times its normal price.
2. **Permissionless trigger.** `sweep()` has no caller check, so the attacker can run it inside its own
   flash-loan callback, right after moving the pool.
3. **One large trade.** The spend builds up over time without a cap per call, so a sweep after 13.7
   hours puts 193,615 BUSD into the pool at once.
4. **Same pool, same direction.** The buyback buys WBNB in the pool where the attacker has just bought
   WBNB, so it raises the price of what the attacker holds.

In short, the protocol buys WBNB at a price the attacker has raised, and the attacker sells into it.

---

## Preconditions

- `sweep()` is callable (permissionless) and the Treasury holds BUSD collateral to spend (it held
  enough to fund a 193,615 BUSD withdrawal at the fork block).
- Deep enough BUSD liquidity to flash-borrow and skew the BUSD/WBNB pool — satisfied by the four
  PancakeSwap-V3 BUSD pairs used as flash sources (~5.44M BUSD aggregate).
- No minimum output on the buyback (`amountOutMin = 0`).
- Working capital is **flash-loaned and fully repaid intra-transaction**, so the attack is
  effectively capital-free beyond gas + ~955 BUSD of flash fees.

---

## Attack walkthrough (with on-chain numbers from the trace)

The manipulated pool is the **BUSD/WBNB** pair `0x58F876…`, where `token0 = WBNB`, `token1 = BUSD`.
All figures are taken from the `Sync`/`Swap`/`Flash` events and `getReserves` calls in
[output.txt](output.txt).

| # | Step | BUSD/WBNB pool after (WBNB \| BUSD) | Attacker BUSD flow | Source |
|---|------|---|---:|---|
| 0 | **Initial** pool state | 30,938.62 \| 7,195,341.84 | — | [output.txt:117](output.txt#L117) |
| 1 | **Flash-borrow** BUSD from 4 V3 pairs: 1,395,162.14 (USDC/BUSD) + 3,017,079.05 (BUSDT/BUSD) + 421,679.79 (WBNB/BUSD) + 605,241.82 (BTCB/BUSD) = **5,439,162.80 BUSD** | unchanged | +5,439,162.80 | [output.txt:41-101](output.txt#L41-L101) |
| 2 | **Buy WBNB first**: swap **5,439,162.80 BUSD → 13,300.11 WBNB** (`swapExactTokensForTokens`) | **17,638.51 \| 12,634,504.64** | −5,439,162.80 BUSD / +13,300.11 WBNB | [output.txt:115-143](output.txt#L115-L143) |
| 3 | **`Elephant.sweep()`** withdraws **193,615.31 BUSD** from Treasury and market-buys ELEPHANT via `[BUSD→WBNB→ELEPHANT]`; the BUSD→WBNB hop gets only 265.56 WBNB, about 729 BUSD each | **17,372.94 \| 12,828,119.95** | (protocol BUSD, not attacker's) | [output.txt:145-254](output.txt#L145-L254) |
| 4 | **Reverse swap**: attacker swaps its **13,300.11 WBNB → 5,554,503.44 BUSD** (`…SupportingFeeOnTransferTokens`) | **30,673.05 \| 7,273,616.51** | +5,554,503.44 BUSD | [output.txt:257-287](output.txt#L257-L287) |
| 5 | **Repay** 4 flash loans + fees (139.52 + 301.71 + 210.84 + 302.62 ≈ **954.68 BUSD**) | unchanged | −5,440,117.48 BUSD | [output.txt:289-353](output.txt#L289-L353) |
| 6 | **Final balance** | — | **114,385.96 BUSD** | [output.txt:356](output.txt#L356) |

**Why it nets a profit:** in step 2 the attacker sold 5,439,162.80 BUSD for 13,300.11 WBNB. In step
4 the same 13,300.11 WBNB bought back 5,554,503.44 BUSD — **115,340.64 BUSD more than it sold for**.
That uplift exists because the protocol's `sweep()` (step 3) bought WBNB with 193,615.31 BUSD
in between: it left more BUSD and less WBNB in the pool, so each WBNB was worth more on the way out. After subtracting the ~954.68 BUSD of flash
fees, the net is **114,385.96 BUSD**.

### Profit / loss accounting (BUSD)

| Item | Amount (BUSD) |
|---|---:|
| Borrowed (4 flash loans) | 5,439,162.80 |
| BUSD sold for WBNB (step 2) | −5,439,162.80 |
| BUSD bought back with WBNB (step 4) | +5,554,503.44 |
| Flash-loan fees repaid (step 5) | −954.68 |
| Principal repaid (step 5) | −5,439,162.80 |
| **Net to attacker** | **+114,385.96** |
| **Funded by** | Elephant `Treasury` BUSD spent by `sweep()` (193,615.31 BUSD) at a raised price |

The Treasury paid 193,615.31 BUSD for WBNB worth about 61,800 BUSD at the normal price, so it overpaid by
about 131,900 BUSD. The attacker kept 114,386 of that; most of the rest stayed in the pool as trading
fees and price impact.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant V3 as "PancakeV3 BUSD pairs (x4)"
    participant R as PancakeRouter
    participant P as "BUSD/WBNB pair (0x58F876)"
    participant E as "Elephant.sweep() (0x8Cf0A)"
    participant T as "Treasury (0xCb5a02)"

    Note over P: Initial reserves<br/>WBNB 30,938.62 | BUSD 7,195,341.84

    rect rgb(255,243,224)
    Note over A,V3: Step 1 — flash-borrow ~5.44M BUSD
    A->>V3: flash() x4 (USDC/BUSDT/WBNB/BTCB pairs)
    V3-->>A: 5,439,162.80 BUSD
    end

    rect rgb(255,235,238)
    Note over A,P: Step 2 — buy WBNB first
    A->>R: swap 5,439,162.80 BUSD -> WBNB
    R->>P: swap()
    P-->>A: 13,300.11 WBNB
    Note over P: WBNB 17,638.51 | BUSD 12,634,504.64<br/>(WBNB price 233 -> 716 BUSD)
    end

    rect rgb(227,242,253)
    Note over A,T: Step 3 — trigger the protocol's buyback at the raised price
    A->>E: sweep()
    Note over E: amount = 50% of the Treasury per day<br/>x time since the last sweep
    E->>T: withdraw(193,615.31 BUSD)
    T-->>E: 193,615.31 BUSD
    E->>R: swapExactTokensForTokensSupportingFeeOnTransferTokens (amountOutMin = 0)
    R->>P: buy WBNB in the same pool (729 BUSD each)
    Note over P: WBNB 17,372.94 | BUSD 12,828,119.95
    end

    rect rgb(232,245,233)
    Note over A,P: Step 4 — sell the WBNB back at the higher price
    A->>R: swap 13,300.11 WBNB -> BUSD
    R->>P: swap()
    P-->>A: 5,554,503.44 BUSD
    Note over P: WBNB 30,673.05 | BUSD 7,273,616.51
    end

    rect rgb(245,245,245)
    Note over A,V3: Step 5 — repay loans + fees
    A->>V3: repay 5,439,162.80 + ~954.68 fees
    end

    Note over A: Net +114,385.96 BUSD (paid by the Treasury)
```

### BUSD/WBNB pool state evolution

```mermaid
flowchart TD
    S0["Stage 0 - Initial<br/>WBNB 30,938.62 | BUSD 7,195,341.84"]
    S1["Stage 1 - After the attacker buys WBNB<br/>WBNB 17,638.51 | BUSD 12,634,504.64<br/>(sold 5.44M BUSD -> 13,300 WBNB)"]
    S2["Stage 2 - After Elephant.sweep()<br/>WBNB 17,372.94 | BUSD 12,828,119.95<br/>(protocol spends 193,615 BUSD in the pool)"]
    S3["Stage 3 - After the attacker sells the WBNB<br/>WBNB 30,673.05 | BUSD 7,273,616.51<br/>(13,300 WBNB -> 5,554,503 BUSD)"]

    S0 -->|"attacker buys WBNB"| S1
    S1 -->|"sweep() spends Treasury BUSD"| S2
    S2 -->|"attacker sells WBNB"| S3

    style S2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S3 fill:#c8e6c9,stroke:#2e7d32
```

### The flaw inside `sweep()`

```mermaid
flowchart TD
    Start(["sweep() - PUBLIC, no caller check"]) --> Amt["amount = Treasury BUSD * 50% per day * time passed"]
    Amt --> Draw["Treasury.withdraw(amount)"]
    Draw --> Min{"minimum output?"}
    Min -- "0 (this contract)" --> Buy["buys at any price,<br/>even one the caller has just raised"]
    Buy --> Broken(["the caller sells WBNB back<br/>into the higher price"])
    Min -. "from a trusted price" .-> Safe(["a raised price makes the call revert"])

    style Buy fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Broken fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Min fill:#fff3e0,stroke:#ef6c00
    style Safe fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Set a real minimum output.** Never swap with `amountOutMin = 0`. Calculate the minimum from a source
   that cannot be moved within one transaction, such as a Chainlink feed or a long-window TWAP. A
   minimum taken from `getAmountsOut(...)` in the same call does not help, because it reads the pool the
   attacker has just moved.
2. **Restrict `sweep()`.** Let only a trusted keeper call it, so that nobody can run it inside their own
   transaction. A keeper can also send it privately, which prevents normal sandwich attacks.
3. **Cap the amount per call.** Many small buybacks are worth much less to an attacker than one large
   one. Limit the BUSD per sweep even when much time has passed.
4. **Skip the buyback when the price looks wrong.** Compare the pool price with the trusted price and stop
   if they differ by more than a few percent.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail to compile under a single `forge test` build):

```bash
_shared/run_poc.sh 2023-12-ElephantStatus_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 34,114,760). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block. Public BSC
  RPCs that prune history fail with `missing trie node` / `historical state ... is not available`,
  and rate-limited endpoints fail with HTTP 429 mid-trace — if that happens, wait ~30s and re-run, or
  run single-threaded (`forge test -vvvvv --threads 1`).
- Result: `[PASS] testExploit()`, ending BUSD balance **114,385.958781021756222682**.

Expected tail:

```
Ran 1 test for test/ElephantStatus_exp.sol:ContractTest
[PASS] testExploit() (gas: 1675092)
  Exploiter BUSD balance before attack: 0.000000000000000000
  Exploiter BUSD balance after attack: 114385.958781021756222682
Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 12.93s
```

---

*Reference: Phalcon analysis — https://twitter.com/Phalcon_xyz/status/1732354930529435940 (Elephant Money / ElephantStatus, BSC, ~$165K total).*

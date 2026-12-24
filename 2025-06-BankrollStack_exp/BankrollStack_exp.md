# BankrollNetworkStack Exploit — After 266 Days Without a Payout, the Contract Paid Out 532% of Its Dividend Pool

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-check · vuln/defi/reward-accounting

> **In one sentence:** the contract promised 2% of its dividend pool for each day since the last payout, without an upper
> limit, and after 266 days this was more than five times the money in the pool.

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo does not whole-compile, so this PoC was
> extracted). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [BankrollNetworkStack.sol](sources/BankrollNetworkStack_16d0a1/BankrollNetworkStack.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **5,385.806 BUSD** (~$5.4K) profit to the attacker, drained from the contract's dividend pool |
| **Vulnerable contract** | `BankrollNetworkStack` — [`0x16d0a151297a0393915239373897bCc955882110`](https://bscscan.com/address/0x16d0a151297a0393915239373897bCc955882110#code) |
| **Victim / pool** | The other holders of the contract. It held 5,400.48 BUSD of their money |
| **Flash-loan source** | PancakeSwap V3 pool `0x4f3126d5DE26413AbDCF6948943FB9D0847d9818` (28,300 BUSD) |
| **Attacker EOA** | [`0x172dca3e72e4643ce8b7932f4947347c1e49ba6d`](https://bscscan.com/address/0x172dca3e72e4643ce8b7932f4947347c1e49ba6d) |
| **Attacker contract** | `0x92c56dd0c9eee1da9f68f6e0f70c4a77de7b2b3c` |
| **Attack tx** | [`0x0706425beba4b3f28d5a8af8be26287aa412d076828ec73d8003445c087af5fd`](https://bscscan.com/tx/0x0706425beba4b3f28d5a8af8be26287aa412d076828ec73d8003445c087af5fd) |
| **Chain / block / date** | BSC / fork at 51,698,203 (attack block 51,698,204) / June 2025 |
| **Compiler** | Solidity v0.6.8, optimizer disabled (200 runs metadata) |
| **Bug class** | Missing limit: dividends grow with time without an end, so the contract promises more money than the dividend pool has |

---

## TL;DR

The contract pays **2% of its dividend pool per day** to its holders. It calculates `pool × 2% × days since the last payout`. **There
is no upper limit.** Nobody had used the contract for 266 days. `266 × 2% = 532%`, so it promised its holders more than five times
the money in the pool. The missing money came from the deposits of other holders.

1. The attacker borrows 28,300 BUSD and buys shares. Now they have 89% of all shares ([output.txt:1600-1609](output.txt)).
2. This purchase starts the payout. The pool has 2,265.34 BUSD, but the contract hands out **12,048.05 BUSD**. The attacker's part
   is 10,765.64.
3. They sell the shares. After two fees of 10%, 22,923 of their own BUSD are left ([output.txt:1632](output.txt)).
4. They withdraw both together: **33,688.64 BUSD** ([output.txt:1642](output.txt)).
5. They repay 28,302.83 BUSD and keep **5,385.81 BUSD** ([output.txt:1565](output.txt)).

---

## Background — what BankrollStack does

You deposit BUSD and get shares. There are fees of 10% when you buy and 10% when you sell. The fees are the income of all holders:

- One fifth of each fee goes to the holders at once.
- The rest goes into a **dividend pool** (`dividendBalance_`). From there, 2% per day are paid out.

There is no timer in a smart contract. The payout is calculated when somebody uses the contract. The function `distribute()` looks at
how much time has passed since the last time.

All the money lies together in one contract: the dividend pool, the deposits, and dividends that holders haven't collected yet. This
is important, because a payout that is too high takes the money of somebody else.

---

## The vulnerable code

```solidity
if (SafeMath.safeSub(now, lastPayout) > distributionInterval && tokenSupply_ > 0) {
    uint256 share = dividendBalance_.mul(payoutRate_).div(100).div(24 hours);   // 2% per day, per second
    uint256 profit = share * now.safeSub(lastPayout);                           // ⚠️ 266 days: 5.32 × the pool
    dividendBalance_ = dividendBalance_.safeSub(profit);                        // ⚠️ stops at 0, no error
    profitPerShare_ = SafeMath.add(profitPerShare_, (profit * magnitude) / tokenSupply_);  // ⚠️ but all of it is promised
    lastPayout = now;
}
```
([BankrollNetworkStack.sol:883-896](sources/BankrollNetworkStack_16d0a1/BankrollNetworkStack.sol#L883-L896))

`safeSub` has a misleading name here. When the result would be negative, it doesn't stop. It returns 0. So nobody noticed that
the pool didn't have enough money.

---

## Root cause — why it was possible

**The contract takes at most 100% from the pool, but it promises 532%.**

| | BUSD |
|---|---:|
| Dividend pool before the attack | 1.34 |
| + 80% of the attacker's own fee | 2,264.00 |
| **Dividend pool at the payout** | **2,265.34** |
| `2% per day × 266 days` | × 5.32 |
| **Promised to the holders** | **12,048.05** |
| Not covered by anything | 9,782.71 |

You can see that the pool was almost empty. The attacker filled it with their own fee, and the contract multiplied this fee by five.

### What is not the cause

- **The large share for a short time.** An older version of this page said that the attacker captured the savings of many months.
  But the pool had only 1.34 BUSD. With a correct limit, the same attack loses 3,355.61 BUSD.
- **The order "first buy, then pay out".** It gives a new holder a part of an old payout. This isn't fair, and you should change
  it. But it only shares money that really exists.
- **The sale and its fee.** The attacker gets back their own money, minus fees.
- **The flash loan.** It only gives the money for the purchase.

---

## Preconditions

- Nobody has used the contract for more than 50 days. From then on, the payout is higher than the pool. Here it was 266 days.
- The contract holds money of other holders.
- The attacker can buy most of the shares. A flash loan of 28,300 BUSD is enough. The fee is 2.83 BUSD.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount (BUSD) | Trace |
|---|---|---:|---|
| 1 | Flash loan from PancakeSwap V3 | +28,300 | [output.txt:1587](output.txt) |
| 2 | **`buy()`**: 25,470 shares, fee 2,830 | −28,300 | [output.txt:1600-1609](output.txt) |
| 3 | Inside `buy()`: the payout for 266 days | attacker's part 10,765.64 | [output.txt:1613](output.txt) |
| 4 | **`sell()`** all shares, fee 10% | 22,923 to collect | [output.txt:1632](output.txt) |
| 5 | **`withdraw()`** | **+33,688.64** | [output.txt:1642](output.txt) |
| 6 | Repay the loan | −28,302.83 | [output.txt:1657](output.txt) |

Before the attack the contract held 5,400.48 BUSD. After it, 11.84 BUSD remain.

---

## Profit / loss accounting (BUSD)

| | Amount |
|---|---:|
| Own money that comes back (28,300 × 0.9 × 0.9) | 22,923.00 |
| Dividends | 10,765.64 |
| **Withdrawn** | **33,688.64** |
| Repaid with the fee | −28,302.83 |
| **Profit** | **5,385.81** |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant P as PancakeSwap V3
    participant B as BankrollNetworkStack

    P->>A: 28,300 BUSD (loan)
    A->>B: buy()
    B-->>A: 25,470 shares, 89% of all
    rect rgb(255,235,238)
    Note over B: last payout 266 days ago<br/>pool: 2,265 BUSD<br/>promised: 12,048 BUSD
    end
    A->>B: sell()
    A->>B: withdraw()
    B-->>A: 33,689 BUSD, partly other holders' money
    A->>P: 28,303 BUSD
```

### How the promise grows with time

```mermaid
flowchart TD
    D1["1 day: 2% of the pool"] --> D50["50 days: 100%"]
    D50 --> D266["266 days: 532%"]
    D266 --> Q{"More than the pool has?"}
    Q -- "original: not checked" --> X["Other holders' deposits<br/>pay for it"]
    Q -- "fixed: at most the pool" --> G["Nobody loses anything"]

    style D50 fill:#fff3e0,stroke:#ef6c00
    style D266 fill:#ffcdd2,stroke:#c62828
    style X fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each number

- **28,300 BUSD**: enough to get 89% of the shares and to fill the pool with the fee.
- **22,923 BUSD**: 28,300 after two fees of 10%.
- **10,765.64 BUSD**: 89% of 12,048.05.
- **28,302.83 BUSD**: the loan and 0.01% for PancakeSwap.

---

## Remediation

1. **Never pay out more than the pool has.** One line is enough. See the Fix section.
2. **Don't use a subtraction that hides errors.** If a result would be negative, the contract should stop.
3. **Call `distribute()` before the new shares are created.** Then a new holder gets nothing for the time before the purchase.
4. **Limit the time for one payout**, for example to one day.
5. **Test long breaks.** What happens when nobody uses the contract for a year?

---

## Fix

**Never drip more than `dividendBalance_` into `profitPerShare_`.** `distribute()` now clamps the
time-based drip to the pool it is drawn from. One line changes (it replaces a comment line, so no
other line moves); storage layout, external interface and constructor are unchanged.

```diff
             uint256 share = dividendBalance_.mul(payoutRate_).div(100).div(24 hours);
             //divide the profit by seconds in the day
             uint256 profit = share * now.safeSub(lastPayout);
-            //share times the amount of time elapsed
+            if (profit > dividendBalance_) profit = dividendBalance_; //share times the amount of time elapsed, never more than the pool
             dividendBalance_ = dividendBalance_.safeSub(profit);
 
             //Apply divs
```

**Why it stops the exploit.** At the fork block `lastPayout` was 22,975,572 s (~266 days) old, so
the drip run by the attacker's `buy()` was `share × elapsed` = 5.32 × the pool: **12,048.05 BUSD**
against a `dividendBalance_` of **2,265.34 BUSD** (1.34 BUSD left in the pool plus 2,264 BUSD of the
attacker's own buy fee). `safeSub()` floored `dividendBalance_` at 0, but `profitPerShare_` was still
raised by the full 12,048 BUSD, and the attacker's 89% of the supply turned that into the
10,765.64 BUSD drip claim. With the clamp, the same buy releases at most 2,265.34 BUSD; the
attacker's share is 2,024.22 BUSD, so `withdraw()` pays **24,947.22 BUSD** (22,923 + 2,024.22) instead
of 33,688.64. That is less than the 28,302.83 BUSD flash-loan repayment, so the repayment reverts with
`BEP20: transfer amount exceeds balance`, the flash loan unwinds and the contract keeps its
5,400.48 BUSD.

**Provenance.** Derived. The Phalcon and TenArmor alerts linked by the PoC report the incident; no
post-mortem with a fix, fix commit or patched redeploy of this contract was found. The patch removes
the unbacked credit read off the fork-block state above. In
the same state, the 5,400.48 BUSD the contract held was not `dividendBalance_` (which held 1.34 BUSD).
About 3,034 BUSD of it backed the other holders' 3,034.02 tokens (tokens are minted 1:1 from the BUSD
left after the entry fee), and the remaining ~2,365 BUSD was their credited, unclaimed dividends. The
attacker's share of the unbacked drip was paid out of that money, so the 5,388.6 BUSD the contract
lost came from the other holders' principal as well as their dividends. Remediation item 3
(run `distribute()` before `purchaseTokens()`) is a further hardening against zero-hold capture of a
large real pool, not what made this transaction profitable: the 10,765.64 BUSD drip the attacker
captured is 89% of the 2,265.34 BUSD pool (almost all of it their own fee) plus 89% of 9,782.71 BUSD
that was never in the pool. The clamp alone leaves one trade-off: after 50 or more idle days, a single
`distribute()` releases the whole (real) pool at once, and because `purchaseTokens()` adds the buyer's
tokens to `tokenSupply_` before it runs, a buyer can take a pro-rata share of that pool without holding
through the period. Capping the elapsed time (for example at one day) or running `distribute()` before
minting, as item 3 suggests, would close that too.

**Verified with Foundry.** The patched source
([patch/src/BankrollNetworkStack.sol](patch/src/BankrollNetworkStack.sol)) is compiled with the
on-chain contract's exact compiler settings (Solidity 0.6.8, optimizer off) and etched over the live
`BankrollNetworkStack` at the fork block
([patch/runtime/](patch/runtime/0x16d0a151297a0393915239373897bcc955882110.hex)).
[test/BankrollStack_patch.sol](test/BankrollStack_patch.sol) runs the same attack against both
versions:

```bash
_shared/run_poc.sh 2025-06-BankrollStack_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsStack` (control, original code) | PASS: attacker nets 5,385.806 BUSD; the contract's BUSD drops from 5,400.48 to 11.84 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `BEP20: transfer amount exceeds balance`; the contract keeps 5,400.48 BUSD, the attacker gets 0 |
| `test_patched_roundTripCannotExceedPool` (same buy/sell/withdraw with 28,300 BUSD of own money) | PASS: the buy credits 2,265.34 BUSD of drip (exactly the pool), the round trip returns 24,947.22 BUSD, the contract is not drained |
| `test_patched_dailyDripStillPaysHolders` (functionality) | PASS: after a 5,000 BUSD donation and one day, the next buy drips 101.6 BUSD (2% of the pool incl. the buy fee); the holder's pro-rata 70.70 BUSD is credited and `withdraw()` pays it |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `distribute()`. "Go to the fix" stops on the clamp inside the buy's
`distribute()`; the walkthrough follows the attack to the repayment that now reverts.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo does not
whole-compile under `forge test`):

```bash
_shared/run_poc.sh 2025-06-BankrollStack_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 51,698,203). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block.
- The PoC ([test/BankrollStack_exp.sol](test/BankrollStack_exp.sol)) flash-loans BUSD from a PancakeSwap
  V3 pool and runs `buy → sell → withdraw → repay` inside `pancakeV3FlashCallback`.

Expected tail:

```
[PASS] testExploit() (gas: 362053)
Logs:
  Attacker Before exploit BUSD Balance: 0.000000000000000000
  Attacker After exploit BUSD Balance: 5385.806481875051588537

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Vulnerable contract: [`BankrollNetworkStack` 0x16d0a1…2110](https://bscscan.com/address/0x16d0a151297a0393915239373897bCc955882110#code).
References from the PoC header: Phalcon post-mortem (https://x.com/Phalcon_xyz/status/1943518566831296566),
TenArmor (https://x.com/TenArmorAlert/status/1935618109802459464).*

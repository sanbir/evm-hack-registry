# SinstakeNetworkZombie Exploit — After 718 Days Without a Payout, the Contract Paid Out 14 Times Its Dividend Pool

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/missing-check · vuln/defi/reward-accounting
>
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). Vulnerable contract source is verified on BscScan and was fetched into [sources/SinstakeNetworkZombie_731472/SinstakeNetworkZombie.sol](sources/SinstakeNetworkZombie_731472/SinstakeNetworkZombie.sol).
---
## Key info

| | |
|---|---|
| **Loss** | ~705.13 USD (~1.1016 WBNB realized as profit) [output.txt:1564,1565,1784] |
| **Vulnerable contract** | `SinstakeNetworkZombie` — [`0x7314729D691fD074DBbA03ca3c6eF3BE61b31D34`](https://bscscan.com/address/0x7314729D691fD074DBbA03ca3c6eF3BE61b31D34) |
| **Attacker EOA** | [`0xc49f2938327aa2cdc3f2f89ed17b54b3671f05de`](https://bscscan.com/address/0xc49f2938327aa2cdc3f2f89ed17b54b3671f05de) |
| **Attack contract** | [`0xd599588b08eb167ee455f4bdac46fe162e7a6515`](https://bscscan.com/address/0xd599588b08eb167ee455f4bdac46fe162e7a6515) |
| **Attack tx** | [`0x8b8e655c0ab0cd400e23e6d6a935aa23226a8a060bb37f40663f2d81ee63b94f`](https://bscscan.com/tx/0x8b8e655c0ab0cd400e23e6d6a935aa23226a8a060bb37f40663f2d81ee63b94f) |
| **Chain / block / date** | BNB Chain (BSC) / fork block 51,737,496 / 2025-06-19 |
| **Compiler** | Solidity `^0.6.12` (verified on BscScan) |
| **Bug class** | Missing limit: dividends grow with time without an end, so the contract promises more tokens than the dividend pool has |

## TL;DR

The contract pays **2% of its dividend pool per day** to its holders. It calculates `pool × 2% × days since the last payout`, **without
an upper limit**. The last payout was 718 days ago. `718 × 2% = 1436%`. So the contract promised more than 14 times the ZOMBIE in the
pool, and other holders' deposits paid for it.

1. The attacker borrows ZOMBIE tokens from a trading pair.
2. They give 10,000 ZOMBIE to the dividend pool as a present and buy shares ([output.txt:1646-1664](output.txt)). Now the pool has about
   11,341 ZOMBIE.
3. The purchase starts the payout. The contract hands out about **162,800 ZOMBIE**. The attacker has 37% of the shares.
4. They sell the shares and withdraw. The contract sends **72,419.6 ZOMBIE** ([output.txt:1706](output.txt)).
5. They give the borrowed tokens back, sell the rest and keep **1.1017 WBNB**, about $705 ([output.txt:1564-1565](output.txt)).

---

## Background — what SinstakeNetworkZombie does

You deposit ZOMBIE and get shares. Buying and selling cost 10% each. These fees are the income of all holders. One fifth of a fee is
paid at once. The rest goes into the **dividend pool**, and 2% of the pool per day are paid out.

Anyone can also give tokens to the pool with `donatePool()`.

The payout is calculated in `distribute()` when somebody uses the contract. It looks at the time since the last payout.

ZOMBIE has a tax of 5% on each transfer. So the receiver gets a little less than the sender sends. ZOMBIE has 9 decimals.

---

## The vulnerable code

```solidity
if (SafeMath.safeSub(now, lastPayout) > distributionInterval && tokenSupply_ > 0) {
    uint256 share = dividendBalance_.mul(payoutRate_).div(100).div(24 hours);   // 2% per day, per second
    uint256 profit = share * now.safeSub(lastPayout);                           // ⚠️ 718 days: 14.4 × the pool
    dividendBalance_ = dividendBalance_.safeSub(profit);                        // ⚠️ stops at 0, no error
    profitPerShare_ = SafeMath.add(profitPerShare_, (profit * magnitude) / tokenSupply_);  // ⚠️ but all of it is promised
    lastPayout = now;
}
```
([SinstakeNetworkZombie.sol:649-662](sources/SinstakeNetworkZombie_731472/SinstakeNetworkZombie.sol#L649-L662))

This `safeSub` returns 0 when the result would be negative. It doesn't stop. So the contract didn't notice that the money was missing.

---

## Root cause — why it was possible

**The contract takes at most 100% from the pool, but it promises 1436%.**

| | ZOMBIE |
|---|---:|
| Dividend pool at the payout | about 11,341 |
| of this, the attacker's present | 10,000 |
| `2% per day × 718 days` | × 14.4 |
| **Promised to the holders** | **about 162,800** |
| The attacker's part, 37% | about 60,000 |

Here you see why the attacker makes a present first. Each token in the pool is multiplied by 14.4, and 37% of the result comes back
to them. For 1 token they get more than 5.

### What is not the cause

- **`donatePool()` without a waiting time.** An older version of this page said that the attacker gives tokens and takes them back at
  once with a profit. Without the wrong multiplier this is a bad deal. They would get back only 37% of their present. In our test
  with the corrected contract, the same steps lose money.
- **The small number of other shares.** The attacker didn't own nearly everything. They had 13,770 of 37,346 shares.
- **The trading pair.** The attacker only borrowed tokens there and sold the stolen ones.

---

## Preconditions

- Nobody has used the contract for more than 50 days. Here it was 718 days.
- The contract holds deposits of other holders: 48,593.6 ZOMBIE.
- The attacker can borrow ZOMBIE. The trading pair lends them within one transaction.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Borrow 27,300 ZOMBIE from the pair, 25,935 arrive | +25,935 ZOMBIE | [output.txt:1616](output.txt) |
| 2 | **`donatePool(10,000)`** | −10,000 ZOMBIE | [output.txt:1634-1646](output.txt) |
| 3 | **`buy(15,300)`** | 13,770 shares | [output.txt:1652-1664](output.txt) |
| 4 | Inside `buy()`: the payout for 718 days | — | [output.txt:1668](output.txt) |
| 5 | **`sell()`** all shares | 12,393 ZOMBIE to collect | [output.txt:1686](output.txt) |
| 6 | **`withdraw()`** sends 72,419.6 ZOMBIE, 68,798.6 arrive | +68,798.6 ZOMBIE | [output.txt:1696-1706](output.txt) |
| 7 | Give tokens back to the pair, 27,387.36 arrive | loan repaid | [output.txt:1716](output.txt) |
| 8 | Send the other ZOMBIE to the pair, 39,423.4 arrive | — | [output.txt:1741](output.txt) |
| 9 | Get WBNB for them | **+1.1017 WBNB** | [output.txt:1755](output.txt) |

**Result:** the contract falls from 48,593.6 to 208.9 ZOMBIE. The attacker's WBNB balance grows from 0.0000092 to 1.1016724
([output.txt:1564-1565](output.txt)).

---

## Diagrams

### Attack sequence

```mermaid
sequenceDiagram
    autonumber
    participant P as ZOMBIE/WBNB pair
    participant A as Attacker
    participant Z as SinstakeNetworkZombie

    P->>A: 27,300 ZOMBIE (loan)
    A->>Z: donatePool(10,000)
    A->>Z: buy(15,300)
    Z-->>A: 13,770 shares, 37% of all
    rect rgb(255,235,238)
    Note over Z: last payout 718 days ago<br/>pool: 11,341 ZOMBIE<br/>promised: 162,800 ZOMBIE
    end
    A->>Z: sell() and withdraw()
    Z-->>A: 72,420 ZOMBIE, mostly other holders' deposits
    A->>P: repay the loan, sell the rest
    P-->>A: 1.1017 WBNB
```

### Flaw flowchart

```mermaid
flowchart TD
    A["10,000 ZOMBIE as a present"] --> B{"Payout for 718 days"}
    B -- "original: × 14.4" --> X["About 143,500 ZOMBIE promised"]
    X --> X2["37% go to the attacker:<br/>five times the present"]
    B -- "fixed: at most the pool" --> G["At most 10,000 ZOMBIE"]
    G --> G2["37% go to the attacker:<br/>the present is a loss"]

    style B fill:#fff3e0,stroke:#ef6c00
    style X fill:#ffcdd2,stroke:#c62828
    style X2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#c8e6c9,stroke:#2e7d32
    style G2 fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Never pay out more than the pool has.** One line is enough. See the Fix section.
2. **Don't use a subtraction that hides errors.** If a result would be negative, the contract should stop.
3. **Calculate the payout before new shares are created.** Then a new holder gets nothing for the time before the purchase.
4. **Limit the time for one payout**, for example to one day.
5. **Count the tokens that really arrive.** ZOMBIE has a tax, but the contract books the full amount.

---

## Fix

**Never credit more dividends than the drip pool holds.** `distribute()` now caps the time-scaled
`profit` at `dividendBalance_` before adding it to `profitPerShare_`. The change replaces a comment
line, so no line moves; storage layout, constructor and external interface are unchanged.

```diff
             uint256 share = dividendBalance_.mul(payoutRate_).div(100).div(24 hours);
             //divide the profit by seconds in the day
             uint256 profit = share * now.safeSub(lastPayout);
-            //share times the amount of time elapsed
+            if (profit > dividendBalance_) profit = dividendBalance_; //never credit more than the pool holds
             dividendBalance_ = dividendBalance_.safeSub(profit);
```

**Why it stops the exploit.** At the fork, `lastPayout` is 2023-07-02 (storage slot 11 =
`0x64a1fbf4`), about 718 days before the attack. The `distribute()` call at the end of the
attacker's `buy()` therefore computes `profit = dividendBalance_ * 2% per day * 718 days`, about
162,800 ZOMBIE against a pool of about 11,341 ZOMBIE (14.4x). `safeSub` floors `dividendBalance_`
at 0, but the vulnerable code still adds the full 162,800 to `profitPerShare_`. With 13,770 of the
37,346 shares (37%), the attacker's `withdraw()` pays 72,419.6 ZOMBIE out of a contract balance of
72,628.6, mostly other holders' deposits. The donation only helps because this multiplier turns
10,000 donated ZOMBIE into ~143,500 of credited dividends. With the cap, at most the 11,341 ZOMBIE
in the pool is spread over the shares (most of it the attacker's own donation and entry fee), so
`withdraw()` pays 16,574.6 ZOMBIE. The attack contract then holds about 16,381 ZOMBIE but has to
send 28,828.8 ZOMBIE to the pair to settle the flash swap; ZOMBIE's `transfer` reverts with
`SafeMath: subtraction overflow` and the whole transaction unwinds: no WBNB leaves the pair, and
the contract keeps its 48,593.6 ZOMBIE.

**Provenance.** Derived. No post-mortem, fix commit or patched redeploy of `SinstakeNetworkZombie`
was found; the only public reference is the defimon alert. The patch is item 1 of the
Remediation above (bound what one `distribute()` call can pay out), reduced to its minimum: no
payout may exceed the pool that funds it. The trace shows this, not the same-transaction donation
by itself, is what lets the attacker take out more than was put in: without the uncapped multiplier
a donor gets back only its pro-rata share of its own donation and loses money (see the third test
below). A sniping buyer can still share in a backlog that built up before it bought (`buyFor()`
runs `distribute()` after minting), but only up to the pool that exists, not other holders'
principal.

**Verified with Foundry.** The patched source
([patch/src/SinstakeNetworkZombie.sol](patch/src/SinstakeNetworkZombie.sol)) is compiled with the
on-chain contract's exact compiler settings (solc 0.6.12, optimizer 200 runs; the unpatched source
reproduces the on-chain bytecode) and etched over the live contract at the fork block
([patch/runtime/](patch/runtime/0x7314729d691fd074dbba03ca3c6ef3be61b31d34.hex)).
[test/SinstakeZombie_patch.sol](test/SinstakeZombie_patch.sol) runs the unchanged
`SinstakeZombieAttack` against both versions:

```bash
_shared/run_poc.sh 2025-06-SinstakeZombie_exp --match-path test/SinstakeZombie_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPool` (control, original code) | PASS: attacker gains 1.101663174078554953 WBNB; the contract's ZOMBIE falls from 48,593.6 to 208.9 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `SafeMath: subtraction overflow`; attacker WBNB, pair WBNB and the contract's 48,593.6 ZOMBIE unchanged |
| `test_patched_donateBuySellWithdrawLosesMoney` (same steps without the flash swap) | PASS: the idle-gap drip empties the pool and no more; the donate/buy/sell/withdraw loop costs the caller 9,470.1 ZOMBIE |
| `test_patched_dripAndWithdrawStillWork` (functionality) | PASS: a 1-hour drip follows the original 2%-per-day formula exactly; the holder sells and withdraws 817.3 ZOMBIE |

The PoC's own `testExploit()` fails in the offline harness with `CreateCollision` (the dumped state
already has code at the test's first CREATE address), with or without the patch test; the patch
test deploys the same attack contract with CREATE2 to avoid it.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" jumps to the cap inside `distribute()`,
which runs during the attacker's `buy()`.

## How to reproduce

The PoC runs **fully offline** via the shared anvil harness from the committed `anvil_state.json` — no RPC needed.

```bash
_shared/run_poc.sh 2025-06-SinstakeZombie_exp -vvvvv
```

- **Fork:** BNB Chain (BSC, chain id 56), fork block `51,737,496` (PoC rolls forward to `51,737,497` and warps timestamp to `1,750,350,413`).
- **Expected result:** `[PASS] testExploit()` with the attacker WBNB balance going from `0.000009211251839167` to `1.101672385330394120` (profit `1.101663174078554953` WBNB ≈ 705 USD) [output.txt:1562,1564,1565,1784].
- The local run is confirmed passing: `1 tests passed, 0 failed, 0 skipped` at the tail of [output.txt](output.txt).

*Reference: [Telegram alert — defimon_alerts/1319](https://t.me/defimon_alerts/1319).*

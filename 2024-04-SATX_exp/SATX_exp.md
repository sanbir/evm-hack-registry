# SATX Exploit — skim() Makes the Pair Pay the Same Tokens Twice Because of a Missing return

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/incorrect-state-transition · vuln/defi/pair-reserve-desync

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo
> has many unrelated PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [SATX.sol](sources/SATX_Fd80a4/SATX.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~49.34 WBNB** (≈ **$28K** at the time) drained from the SATX/WBNB PancakeSwap pair |
| **Vulnerable contract** | `SATX` token — [`0xFd80a436dA2F4f4C42a5dBFA397064CfEB7D9508`](https://bscscan.com/address/0xFd80a436dA2F4f4C42a5dBFA397064CfEB7D9508#code) |
| **Victim pool** | SATX/WBNB pair — `0x927d7adF1Bcee0Fa1da868d2d43417Ca7c6577D4` (token0 = WBNB, token1 = SATX) |
| **Flash-loan source** | WBNB/CAKE pair — `0x0eD7e52944161450477ee417DE9Cd3a859b14fD0` (PancakeSwap flash-swap) |
| **Attacker EOA** | `0xBEF24B94C205999ea17d2ae4941cE849C9114bfd` |
| **Attacker contract** | `0x9C63d6328C8e989c99b8e01DE6825e998778B103` |
| **Attack tx** | [`0x7e02ee7242a672fb84458d12198fae4122d7029ba64f3673e7800d811a8de93f`](https://bscscan.com/tx/0x7e02ee7242a672fb84458d12198fae4122d7029ba64f3673e7800d811a8de93f) |
| **Chain / block / date** | BSC / 37,914,434 / **April 16, 2024** (block timestamp 1,713,283,732 UTC) |
| **Compiler** | Solidity `v0.8.18`, optimizer **1 run, 200 runs** |
| **Bug class** | A missing `return`: one transfer out of the pair is executed twice |

> Note: the PoC header comment claims "Total Lost: ~999M US$". That figure is the
> attacker's *self-reported* nominal token value (SATX mark-to-pool at the
> manipulated price); the **real** on-chain loss to the pool is the ~49.34 WBNB
> the attacker walked away with, recovered from the `Sync`/`Swap`/`Transfer`
> events in [output.txt](output.txt).

---

## TL;DR

SATX tried to stop bots that take tokens from its trading pair without paying. When it saw such a transfer, it sent the tokens to the token owner. But the code didn't stop there: it also sent the same amount to the bot. So the pair paid twice and lost almost all its SATX. The attacker then sold a normal amount of SATX to this nearly empty pair and took almost all its WBNB.

1. The attacker borrows 60 WBNB and buys half of the pair's SATX for 52 WBNB
   ([output.txt:1710](output.txt), [output.txt:1747](output.txt)). This is a fair price.
2. They send the SATX back to the pair without selling it, and call `skim()`. This function returns tokens that the pair
   has too many of ([output.txt:1753](output.txt), [output.txt:1780](output.txt)).
3. The pair sends **339,553 SATX to the token owner** ([output.txt:1795](output.txt)) and then **another 339,553 SATX**
   to the attacker and the fee account ([output.txt:1796-1800](output.txt)).
4. The pair's SATX reserve falls from 343,018 to **3,465** ([output.txt:1760](output.txt),
   [output.txt:1817](output.txt)). SATX is now about 100 times more expensive.
5. The attacker sells 329,400 SATX and receives **101.49 WBNB** ([output.txt:1854](output.txt)). The profit is
   **49.34 WBNB**.

SATX amounts on this page are raw units divided by 10^18.

---

## Background — what SATX does

SATX is a BSC token with a fee on trades and a PancakeSwap pair with WBNB. Three things are important here:

- **The fee.** A normal buy or sell costs 2.99%.
- **Liquidity detection.** When tokens leave the pair, the token compares the pair's WBNB balance with the saved
  reserve. This is how it guesses what is happening:

| WBNB in the pair | What the token thinks | What it does |
|---|---|---|
| less than the reserve | somebody removes liquidity | sends the tokens, no fee, `return` |
| more than the reserve | a normal buy | sends the tokens with the fee |
| equal to the reserve | **a bot takes tokens for free** | sends the tokens to the owner, **no `return`** |

- **The pool burn.** At most once in four hours, a sell burns 2% of the pair's SATX (`destroyPoolToken()`).

`skim()` is a standard function of the pair. Anyone can call it. If somebody sent tokens to the pair by mistake,
`skim(to)` sends the extra tokens to `to`.

---

## The vulnerable code

```solidity
if(from == uniswapV2Pair){
    (bool ldxDel, bool bot, uint256 usdtAmount) = _isDelLiquidityV2();
    if(bot){
        super._transfer(from, _tokenOwner, amount);      // first payment
                                                         // ⚠️ no return here
    }else if(ldxDel){
        ...
        super._transfer(from, to, amount);
        return ;
    }
}
...
if(_isPairs[from]){
    super._transfer(from, address(this), amount.div(10000).mul(299));
    amount = amount.div(10000).mul(9701);
    ...
}
super._transfer(from, to, amount);                       // ⚠️ second payment
```
([SATX.sol:982-1022](sources/SATX_Fd80a4/SATX.sol#L982-L1022))

---

## Root cause — why it was possible

**The `bot` branch doesn't end the function.** The branch below it has a `return`, this one doesn't. After the first
payment the code continues as if nothing had happened and makes a normal transfer of the same amount.

The pair can't protect itself. It asked the token to send 339,553 SATX. It doesn't know that 679,106 left.

The attacker needed `sync()` to finish the job. This function makes the pair accept its real balance as the new reserve
([output.txt:1812-1817](output.txt)).

### What is not the cause

- **The 2% pool burn.** It ran once in the attack and burned 7,000 SATX ([output.txt:1754](output.txt)). This is a bad
  design, but it took only 2% of the reserve. The double payment took 99% of what was left.
- **`skim()`.** It works as it should: it returns only tokens that somebody sent before. With a correct token the attacker
  would get back less than they sent.
- **The large first swap.** The attacker paid 52 WBNB for half of the SATX. At this price they would lose money.

---

## Preconditions

- The pair can call the `bot` branch. A direct `skim()` always does this, because no WBNB moves.
- The attacker needs many SATX tokens. A 60 WBNB flash loan pays for them.
- No special rights are needed.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | WBNB in the pair | SATX in the pair | Trace |
|---|---|---:|---:|---|
| 1 | Buy a little SATX and add a tiny amount of liquidity | 50.5626 | 700,037 | [output.txt:1602](output.txt), [output.txt:1691](output.txt) |
| 2 | Borrow 60 WBNB from the WBNB/CAKE pair | 50.5626 | 700,037 | [output.txt:1700](output.txt) |
| 3 | Buy half of the SATX: 52 WBNB in; 350,019 SATX and 0.0001 WBNB out | 102.5625 | 350,019 | [output.txt:1746](output.txt) |
| 4 | Send all SATX to the pair. First the 2% burn runs: −7,000 | 102.5625 | 343,018 (saved reserve) | [output.txt:1753-1760](output.txt) |
| 5 | After the fee, 339,553 SATX arrive in the pair | 102.5625 | 682,571 (real balance) | [output.txt:1768](output.txt) |
| 6 | **`skim()`: 339,553 to the owner** | 102.5625 | 343,018 | [output.txt:1795](output.txt) |
| 7 | **and again: 10,153 as a fee, 329,400 to the attacker** | 102.5625 | **3,465** | [output.txt:1796-1800](output.txt) |
| 8 | `sync()` saves the new balance | 102.5625 | 3,465 | [output.txt:1817](output.txt) |
| 9 | Sell 329,400 SATX for 101.4921 WBNB | **1.0704** | 332,866 | [output.txt:1865](output.txt) |
| 10 | Repay 60.1506 WBNB | | | [output.txt:1873](output.txt) |

### Profit accounting (WBNB)

| Item | WBNB |
|---|---:|
| Start | 0.9000 |
| Small buy and tiny liquidity | −0.0020 |
| Half of the SATX | −52.0000 + 0.0001 |
| Payment before the last sell | −0.0001 |
| Last sell | +101.4921 |
| Flash loan fee | −0.1506 |
| **End** | **50.2396** ([output.txt:1893](output.txt)) |
| **Profit** | **49.34** |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant P as SATX/WBNB pair
    participant S as SATX token
    participant O as Token owner

    A->>P: buy half of the SATX for 52 WBNB
    A->>P: send the SATX back, no sale
    A->>P: skim()
    P->>S: send 339,553 SATX to the attacker
    rect rgb(255,235,238)
    S->>O: 339,553 from the pair (bot branch)
    Note over S: no return
    S->>A: 339,553 from the pair, minus the fee
    end
    A->>P: sync(), the reserve is now 3,465 SATX
    A->>P: sell 329,400 SATX
    P-->>A: 101.49 WBNB
```

### One transfer, two payments

```mermaid
flowchart TD
    K["skim(): the pair sends 339,553 SATX"] --> Q{"Did WBNB move?"}
    Q -->|"no"| B["Bot found<br/>send 339,553 to the owner"]
    B -->|"missing return"| N["Normal transfer<br/>send 339,553 again"]
    B -.->|"fixed code"| E["Stop"]
    N --> R["SATX left in the pair: 3,465"]

    style B fill:#fff3e0,stroke:#ef6c00
    style N fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style R fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style E fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **0.001 WBNB of liquidity.** When SATX thinks that somebody removes liquidity, it subtracts the amount from a list of
  liquidity providers. The attacker must be on this list, or the subtraction fails. They need this for step 3.
- **0.0001 WBNB out in the big swap.** The pair now has a little less WBNB than its reserve, so SATX sees a removal of
  liquidity. The attacker gets all 350,019 SATX without the 2.99% fee.
- **52 WBNB.** This is a bit more than the fair price for half of the SATX.
- **0.0001 WBNB before the last sell.** The pair now has a little more WBNB than its reserve, so SATX thinks that somebody
  adds liquidity. The last sell is free of the fee too ([output.txt:1841](output.txt)).
- **60 WBNB.** Enough for the 52 WBNB purchase. The rest stays unused.

---

## Remediation

1. **Add `return` to the `bot` branch.** One line stops this attack.
2. **Better: reject the transfer.** If a transfer looks wrong, `revert` is safer than sending the tokens somewhere else.
3. **Don't guess the user's action from the pair's balances.** Anyone can change them with a tiny payment. The attacker
   used this three times.
4. **Test that a transfer moves exactly `amount`.** A simple check of the sender's balance before and after finds this bug.
5. **Remove the pool burn.** It wasn't the cause here, but burning the pair's tokens has emptied other pools.

---

## Fix

**Stop after redirecting a 'bot' pair outflow to the token owner.** In `_transfer`, the `bot`
branch (SATX leaving the pair while no WBNB moved, which is what `skim()` does) now returns right
after sending the tokens to `_tokenOwner`, as the neighbouring `ldxDel` branch already does. One
added line; no storage layout, constructor or interface change.

```diff
             (bool ldxDel, bool bot, uint256 usdtAmount) = _isDelLiquidityV2();
             if(bot){
                 super._transfer(from, _tokenOwner, amount);
+                return;
             }else if(ldxDel){
                 require(startTime.add(300) < block.timestamp, "swap not start");
                 (uint256 lpDelAmount,) = getLpBalanceByUsdt(usdtAmount);
```

**Why it stops the exploit.** The trace shows where the pair's SATX goes. When the attacker
calls `skim()`, the pair asks SATX to move its surplus (the SATX the attacker just sent in) to the
attacker. No WBNB moved, so `_isDelLiquidityV2()` reports `bot`, and the branch sends the whole
surplus to `_tokenOwner`. Without a `return`, execution then fell through to the normal sell/buy
path, which took the 2.99% fee from the pair and sent the rest of the surplus to the attacker.
The pair paid twice, and after the following `sync()` its SATX reserve was 3,465e18 raw units
instead of 343,018e18. Selling the skimmed SATX into that pool is what pulled out 101.49 WBNB.
With the fix the pair pays the surplus once, to `_tokenOwner`. The attacker receives no SATX and
holds only 1,639 raw units of rounding dust. Selling that buys 0 WBNB, the pair's swap reverts with
`Pancake: INSUFFICIENT_OUTPUT_AMOUNT`, the flash-swap unwinds, and the pair keeps its 50.56 WBNB.
`destroyPoolToken()` still runs and still burns 2% of the pair every four hours; it is the token's
designed deflation and only removes 2%, so the patch leaves it alone.

**Provenance.** Derived. The only public reference, the DeFiHackLabs entry (which links
[this post](https://x.com/bbbb/status/1780341239801393479)), classes the incident as a logic flaw;
no post-mortem text, fixed redeploy or fix commit was reachable. The fix is the missing early
return that the trace points to. The trace shows the
pair debited twice inside `skim()` (a 339,553e18-unit transfer to `_tokenOwner` and another
339,553e18 units, fee plus transfer, to the attacker); the 2% burn alone (7,000e18 units) does not
empty the reserve. The SATX amounts above count raw units divided by 1e18, as the rest of this
write-up does, although `SATX.decimals()` returns 10.

**Verified with Foundry.** The patched source ([patch/src/SATX.sol](patch/src/SATX.sol)) is
compiled with the on-chain contract's compiler settings and etched over the live SATX at the fork
block ([patch/runtime/](patch/runtime/0xfd80a436da2f4f4c42a5dbfa397064cfeb7d9508.hex)).
[test/SATX_patch.sol](test/SATX_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2024-04-SATX_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: attacker ends with 50.2396 BNB from a 0.9 BNB seed; the pair's WBNB reserve falls from 50.5606 to 1.0704 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Pancake: INSUFFICIENT_OUTPUT_AMOUNT`; attacker holds 0 BNB; both pair reserves and the pair's WBNB balance unchanged (50.5606 WBNB) |
| `test_patched_skimDebitsPairOnce` (the decisive step in isolation) | PASS: after a holder sends SATX to the pair, `skim()` sends the surplus once, to `_tokenOwner`; the skimmer gets nothing and the pair keeps exactly its reserve |
| `test_patched_buyAndSellStillWork` (trading still works) | PASS: 1 WBNB buys SATX through the router and selling it back returns 0.9563 WBNB (fees and the pool burn) |

The PoC's own `testExploit` also still passes in the same run.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed SATX. "Go to the fix" stops in `_transfer` on the redirect to
`_tokenOwner` during `skim()`, right above the added `return;`.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo
fails to whole-compile because of unrelated PoCs):

```bash
_shared/run_poc.sh 2024-04-SATX_exp --mt testExploit -vvvvv
```

- RPC: a **BSC archive** endpoint is required (the fork block 37,914,434 is from
  April 2024). `foundry.toml` uses `https://bsc-mainnet.public.blastapi.io`, which
  serves historical state at that block; most pruned public BSC RPCs fail with
  `header not found` / `missing trie node`.
- The attacker seeds itself with `0.900000001 ether` via `vm.deal` and wraps 0.9 WBNB;
  the rest of the WBNB used intra-tx comes from the 60-WBNB PancakeSwap flash-swap and
  is repaid before the transaction ends.

Expected tail (from [output.txt](output.txt)):

```
[PASS] testExploit() (gas: 805729)
...
    ├─ [3262] WBNB::transfer(pair_WBNB_CAKE: [0x0eD7e52944161450477ee417DE9Cd3a859b14fD0], 60150600000000000000 [6.015e19])
    ...
    ├─ [534] WBNB::balanceOf(ContractTest: [0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496]) [staticcall]
    │   └─ ← [Return] 50239562081329246313 [5.023e19]
    ├─ [9181] WBNB::withdraw(50239562081329246313 [5.023e19])
    ...
Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 15.72s (14.39s CPU time)

Ran 1 test suite in 19.02s (15.72s CPU time): 1 tests passed, 0 failed, 0 skipped (1 total tests)
```

The attacker ends with **50.2395 WBNB** having spent **0.9 WBNB**, a profit of
**≈ 49.34 WBNB** — equal to the SATX/WBNB pool's WBNB reserve that was drained
(50.5606 → 1.0704 WBNB).

---

*Reference: DeFiHackLabs — SATX, BSC, 2024-04-16, tx
`0x7e02ee7242a672fb84458d12198fae4122d7029ba64f3673e7800d811a8de93f`.*

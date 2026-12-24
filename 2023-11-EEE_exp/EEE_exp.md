# EEE-COIN Exploit — Public Router Buys EEE at the Spot Price with Its Own Liquidity

> **Vulnerability classes:** vuln/oracle/spot-price · vuln/oracle/price-manipulation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.).
> Full verbose trace: [output.txt](output.txt).
> The router with the bug (`0x5002F2D9…`) is **unverified**, so its behaviour is read from the trace.
> Verified token source (context only): [sources/EEECOIN_297f39/EEECOIN.sol](sources/EEECOIN_297f39/EEECOIN.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~**$22,814 USDT** net to the attacker (balance 26.51 → 22,840.94 USDT) |
| **Vulnerable contract** | EEE swap router — [`0x5002F2D9Ac1763F9cF02551B3A72a42E792AE9Ea`](https://bscscan.com/address/0x5002F2D9Ac1763F9cF02551B3A72a42E792AE9Ea) (unverified) |
| **Token** | `EEECOIN` — [`0x297f3996Ce5C2Dcd033c77098ca9e1acc3c3C3Ee`](https://bscscan.com/address/0x297f3996Ce5C2Dcd033c77098ca9e1acc3c3C3Ee#code) |
| **Manipulated pool** | EEE/USDT PancakeSwap pair — `0x0506e571ABa3dD4C9d71bEd479A4e6d40d95C833` |
| **Attacker EOA** | [`0xb06d402705ad5156b42e4279903cbd7771cf59c9`](https://bscscan.com/address/0xb06d402705ad5156b42e4279903cbd7771cf59c9) |
| **Attacker contract** | [`0x9a16b5375e79e409a8bfdb17cfe568e533c2d7c5`](https://bscscan.com/address/0x9a16b5375e79e409a8bfdb17cfe568e533c2d7c5) |
| **Attack tx** | [`0x7312d9f9c13fc69f00f58e92a112a3e7f036ced7e65f7e0fa67382488d5557dc`](https://bscscan.com/tx/0x7312d9f9c13fc69f00f58e92a112a3e7f036ced7e65f7e0fa67382488d5557dc) |
| **Chain / block / date** | BSC / 33,940,983 / **Nov 30, 2023** (block ts `1701335952`) |
| **Compiler** | Token: Solidity v0.8.14 (`v0.8.14+commit.80d49f37`), optimizer **1 run** |
| **Bug class** | Spot-price sale with no price impact — the router pays for EEE at the pool's current ratio, out of its own LP tokens, for any caller |

---

## TL;DR

EEE-COIN had its own router for selling EEE. The router held **88% of the LP tokens** of the EEE/USDT
PancakeSwap pair. When someone calls `swap(EEE, amount)`, it does not sell the EEE into the pool. It
**removes its own liquidity** instead: as many LP tokens as are worth `amount` EEE, which also frees the
matching USDT. Then it pays the caller **65% of that USDT**.

That prices every sale at the pool's current ratio, `USDT reserve ÷ EEE reserve`, with no price impact.
The ratio can be moved in the same transaction. The attacker:

1. Took **750,000 USDT** in a flash swap and bought **52,000,000 EEE** from the thin EEE/USDT pair. The
   price went from **0.00125 to 0.0906 USDT per EEE**, about 72 times higher.
2. Called `router.swap()` **8 times** with 8.6M EEE in total. The router redeemed its LP tokens at the
   raised price and paid out **586,464 USDT**. The price did not fall: it rose to 0.150.
3. Sold the remaining 40.8M EEE into the pair for another **188,300 USDT**.
4. Repaid **751,950 USDT**.

Net: **+22,814 USDT**, paid by the router's liquidity.

---

## Background

- **`EEECOIN`** ([source](sources/EEECOIN_297f39/EEECOIN.sol)) is an ERC-20 with a 5% fee on trades with
  its pairs ([EEECOIN.sol:634-635](sources/EEECOIN_297f39/EEECOIN.sol#L634-L635)). That is why the
  attacker receives 49.4M of the 52M EEE it buys. The token's code is not what loses the money.
- **The EEE/USDT pair** `0x0506e571…` is a normal PancakeSwap pair (`token0 = EEE`, `token1 = USDT`). It
  was very thin: about 61.1M EEE and only 76,389 USDT before the attack.
- **The router** `0x5002F2D9…` belongs to the EEE project. It held **1,906,590.70 of the pair's
  2,157,588.70 LP tokens**, and anyone can call its `swap(address token, uint256 amount)`.

---

## The vulnerable code

The router is unverified. The trace of the first call, `swap(EEE, 3,000,000)`
([output.txt:68-300](output.txt#L68-L300)), shows every step:

```solidity
// Rebuilt from the trace; names are ours
function swap(address token, uint256 amount) external {              // ⚠️ anyone can call
    (uint256 reserveEEE, ) = pair.getReserves();                     // ⚠️ current reserves
    uint256 lp = pair.totalSupply() * amount / reserveEEE;           // LP worth `amount` EEE
    if (lp > pair.balanceOf(address(this))) return;                  // the 9th call ends here

    EEE.transferFrom(msg.sender, address(this), amount);
    (, uint256 usdt) = router.removeLiquidity(EEE, USDT, lp, 0, 0, address(this), ...); // ⚠️ own LP

    buyAndBurn(usdt * 10 / 100);        // buys EEE from the pair for 0x…dEaD
    addLiquidity(usdt * 20 / 100);      // puts some liquidity back
    USDT.transfer(walletA, usdt * 2 / 100);
    USDT.transfer(walletB, usdt * 3 / 100);
    USDT.transfer(msg.sender, usdt * 65 / 100);                      // ⚠️ paid at the spot price
    // the remaining EEE: 40% burned, 60% to a project wallet
}
```

With the numbers of the first call: 3,000,000 EEE is 32.9% of the pair's EEE, so the router removes 32.9%
of all liquidity and gets back **271,744.58 USDT**. That is exactly 3,000,000 × 0.0906, the spot price for
the full amount. The caller receives 65% of it, **176,633.97 USDT**.

---

## Root cause — why it was possible

**The router values the caller's EEE at the pair's current reserve ratio and pays with its own liquidity.**

1. **The spot price is used as the sale price.** `reserveUSDT / reserveEEE` can be set to almost anything
   within one transaction by whoever has enough USDT, and a flash swap provides it.
2. **The sale has no price impact.** Selling into the pair would push the price down with every token.
   Removing liquidity takes both tokens out in proportion, so the ratio stays the same. The burn step
   even raises it. The attacker could sell 8.6M EEE without the price ever falling.
3. **The router pays from its own LP tokens, for anyone.** There is no caller check, no limit per block
   and no minimum time between buying and selling.
4. **`amountMin = 0` in `removeLiquidity`.** The router accepts any split of EEE and USDT, so it does not
   notice that the pool is far away from its normal state.

The 35% that the router keeps from each payout is not enough protection: the price had been raised
about 72 times.

---

## Preconditions

- The router holds a large share of the pair's LP tokens (88% here).
- The pair is thin enough that the attacker can move its price a long way (76,389 USDT here).
- Working capital, which a flash swap from the deep WBNB/USDT pair (`0xa75C7EeF…`) provides
  ([EEE_exp.sol:58](test/EEE_exp.sol#L58)).

---

## Attack walkthrough (with on-chain numbers from the trace)

Pool columns show the pair's reserves after each step, from the `Sync` events in
[output.txt](output.txt).

| # | Step | Pool EEE | Pool USDT | Price (USDT/EEE) | USDT to attacker |
|---|------|---------:|----------:|------:|-----------------:|
| 0 | Before the attack | 61,123,155.78 | 76,389.37 | 0.00125 | — |
| 1 | Flash swap: borrow 750,000 USDT | — | — | — | +750,000.00 |
| 2 | Buy 52,000,000 EEE (49.4M arrive) | 9,123,155.78 | 826,389.37 | 0.0906 | −750,000.00 |
| 3 | `router.swap(EEE, 3,000,000)` | 6,383,174.58 | 636,168.16 | 0.0997 | +176,633.97 |
| 4 | `router.swap(EEE, 800,000)` #1 | 5,660,016.07 | 580,356.72 | 0.1025 | +51,824.91 |
| 5 | `router.swap(EEE, 800,000)` #2 | 4,936,371.25 | 522,936.43 | 0.1059 | +53,318.84 |
| 6 | `router.swap(EEE, 800,000)` #3 | 4,212,074.97 | 463,612.61 | 0.1101 | +55,086.40 |
| 7 | `router.swap(EEE, 800,000)` #4 | 3,486,860.48 | 401,974.81 | 0.1153 | +57,235.11 |
| 8 | `router.swap(EEE, 800,000)` #5 | 2,760,254.49 | 337,416.47 | 0.1222 | +59,947.02 |
| 9 | `router.swap(EEE, 800,000)` #6 | 2,031,289.02 | 268,961.47 | 0.1324 | +63,565.36 |
| 10 | `router.swap(EEE, 800,000)` #7 | 1,297,440.35 | 194,812.29 | 0.1502 | +68,852.81 |
| 11 | `router.swap(EEE, 800,000)` #8 — does nothing | 1,297,440.35 | 194,812.29 | 0.1502 | 0 |
| 12 | Send 40,800,000 EEE to the pair (38.76M arrive) and swap | 40,057,440.35 | 6,512.29 | 0.0002 | +188,300.00 |
| 13 | Repay the flash swap | — | — | — | −751,950.00 |

The eighth 800,000 call would need about 243,500 LP tokens, but the router has only 143,932.76 left, so
it returns without doing anything ([output.txt:1968-1990](output.txt#L1968-L1990)).

### Profit accounting (USDT)

| Direction | Amount |
|---|---:|
| Received — 8 router calls | +586,464.43 |
| Received — final sale into the pair | +188,300.00 |
| Spent — buying 52M EEE | −750,000.00 |
| Spent — flash-swap fee (0.26%) | −1,950.00 |
| **Net profit** | **+22,814.43** |

The router's other payouts explain the three addresses listed as "other findings" in the PoC header:
`0xe568…69a8` (18,045 USDT) and `0xfef7…fc0d` (27,068 USDT) are the wallets that get 2% and 3% of each
call, and `0xde19…4d02` (9,358,702 EEE) gets 60% of the router's leftover EEE.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as Attacker
    participant F as WBNB/USDT Pair (0xa75C7E)
    participant P as EEE/USDT Pair (0x0506e5)
    participant R as EEE router (0x5002F2)

    Note over P: 61.1M EEE / 76,389 USDT<br/>price 0.00125
    Note over R: holds 88% of the LP tokens

    rect rgb(255,243,224)
    Note over A,P: Raise the price
    A->>F: flash swap 750,000 USDT
    F-->>A: 750,000 USDT
    A->>P: buy 52,000,000 EEE
    Note over P: 9.12M EEE / 826,389 USDT<br/>price 0.0906
    end

    rect rgb(255,235,238)
    Note over A,R: Sell at the spot price, no price impact
    loop 8 calls, 8.6M EEE in total
        A->>R: swap(EEE, amount)
        R->>P: removeLiquidity with its own LP
        P-->>R: amount EEE + USDT at the current ratio
        R-->>A: 65% of the USDT
    end
    Note over P: 1.30M EEE / 194,812 USDT<br/>price 0.150
    end

    rect rgb(243,229,245)
    Note over A,F: Finish
    A->>P: sell 40.8M EEE
    P-->>A: 188,300 USDT
    A->>F: repay 751,950 USDT
    end

    Note over A: Net +22,814 USDT
```

### The flaw: selling through the pool vs. through the router

```mermaid
flowchart TD
    S(["Sell X EEE"]) --> W{"Where?"}
    W -- "into the pair" --> P1["EEE goes in, USDT comes out"]
    P1 --> P2(["the price falls with every token sold"])
    W -- "router.swap()" --> R1["LP tokens worth X EEE at the<br/>current reserves are removed"]
    R1 --> R2["EEE and USDT leave in proportion,<br/>so the price does not fall"]
    R2 --> R3(["65% of X * spot price paid to the caller,<br/>taken from the router's own liquidity"])

    style P2 fill:#c8e6c9,stroke:#2e7d32
    style R1 fill:#fff3e0,stroke:#ef6c00
    style R3 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Remediation

1. **Do not pay callers at the spot price.** Sell the caller's EEE through the pair (`swapExactTokens…`),
   so the sale has the normal price impact, and pay out only what the pair returns.
2. **Do not fund user trades from protocol-owned liquidity.** If the project wants to support sales this
   way, value the EEE with a time-weighted average price (TWAP) and cap the payout.
3. **Compare the spot price with a TWAP before acting** and revert when they differ too much. A price 72
   times above normal would have failed any such check.
4. **Limit the size and speed.** Cap the LP tokens one call or one block may redeem, and do not let an
   address sell in the block in which it bought.
5. **Set real minimum amounts** in `removeLiquidity` and in the burn swap instead of `0`.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo mixes
many unrelated PoCs that do not compile under one `forge test`):

```bash
_shared/run_poc.sh 2023-11-EEE_exp --mt testExploit -vvvvv
```

- RPC: a **BSC archive** endpoint is required (the fork block 33,940,983 is from Nov 2023).
  `foundry.toml` configures an archive-capable BSC RPC; most pruned public RPCs reject this block
  with `missing trie node`.
- Result: `[PASS] testExploit()`.

Expected tail:

```
Ran 1 test for test/EEE_exp.sol:ContractTest
[PASS] testExploit() (gas: 3016066)
Logs:
  [Begin] Attacker USDT before exploit: 26510000000000000000
  [End] Attacker USDT after exploit: 22840939976888383296284
  [End] Profit in $: 22814
```

The trace referenced throughout this document is [output.txt](output.txt); the exploit code is
[test/EEE_exp.sol](test/EEE_exp.sol); the verified token source is
[sources/EEECOIN_297f39/EEECOIN.sol](sources/EEECOIN_297f39/EEECOIN.sol).

---

*Reference: DeFiHackLabs — `src/test/2023-11/EEE_exp.sol`; attacker EOA
`0xb06d402705ad5156b42e4279903cbd7771cf59c9`, tx
`0x7312d9f9…8d5557dc` on BSC. The other addresses listed in the PoC header are wallets
that the router pays on every call.*

# BOBO_BOY (BOB) Exploit — Transfers from the Pair to the Router Are Credited Twice

> **Vulnerability classes:** vuln/logic/state-update · vuln/accounting/double-count

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains several unrelated PoCs
> that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [BOBO_BOY.sol](sources/BOBO_BOY_700eE2/BOBO_BOY.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~3.008 BNB** profit drained from the BOB/WBNB PancakeSwap pair (PoC header: "~3 BNB") |
| **Vulnerable contract** | `BOBO_BOY` (ticker **BOB**) — [`0x700eE24c350739e323Dcf6A50Ae3E7A3329C86aE`](https://bscscan.com/address/0x700eE24c350739e323Dcf6A50Ae3E7A3329C86aE#code) |
| **Victim pool** | BOB/WBNB PancakePair (`cakeLP`) — [`0x7CafdAaa0ba0F471c800DBaca94bDB943311939d`](https://bscscan.com/address/0x7CafdAaa0ba0F471c800DBaca94bDB943311939d) |
| **Helper contract (controller)** | `0xfa09693B851a9e417Fbfa28bcd744053e683cC4C` (unverified) — `preventBotPurchase`/`validation` hook |
| **Flash-loan source** | DODO DPP `0x81917eb96b397dFb1C6000d28A5bc08c0f05fC1d` (100 WBNB, fee 0) |
| **Attacker EOA** | [`0xcb733f075ae67a83a9c5f38a0864596e338a0106`](https://bscscan.com/address/0xcb733f075ae67a83a9c5f38a0864596e338a0106) |
| **Attacker contract** | [`0x0fe1983b8972630c866fe77ad873a66ec598b685`](https://bscscan.com/address/0x0fe1983b8972630c866fe77ad873a66ec598b685) |
| **Attack tx** | [`0xfb14292a531411f852993e5a3ba4e7eb63ed548220267b9b3f4aacc5572d3a58`](https://bscscan.com/tx/0xfb14292a531411f852993e5a3ba4e7eb63ed548220267b9b3f4aacc5572d3a58) |
| **Chain / block / date** | BSC / 34,428,628 (forked at `34,428,627`) / **2023-12-17** |
| **Compiler** | Solidity **v0.8.19**, optimizer **off** (200 runs metadata) |
| **Bug class** | Broken token transfer accounting: a transfer between two market addresses runs the buy block and the sell block, so the recipient is credited twice |

---

## TL;DR

`BOBO_BOY` is a fee-on-transfer token whose `_transfer` ([BOBO_BOY.sol:470-503](sources/BOBO_BOY_700eE2/BOBO_BOY.sol#L470-L503))
splits its fee logic into **two independent `if` blocks** — one for `isMarket(from)` (a "buy"), one for
`isMarket(to)` (a "sell"). They are **not** mutually exclusive. When both conditions are true, the sender is
debited once, but the recipient is credited twice:

```solidity
uint256 fromBalance = _balances[from];          // snapshot ONCE
...
if (isMarket(from)) {                            // buy branch
    _balances[from] = fromBalance - amount;      // writes from
    _balances[to]  += amount - fee;              // credits to
}
if (isMarket(to)) {                              // sell branch (NOT else-if)
    _balances[from] = fromBalance - amount;      // same value again: from is debited only once
    _balances[to]  += amount - fee;              // credits to AGAIN
}
```

`isMarket` is true for the PancakeSwap **pair** and for the PancakeSwap **router**. So when the pair sends BOB to
the router, both blocks run and the router receives `amount + (amount − 3%)`, about **1.97 times** what the pair
paid. The attacker makes the pair do this by calling `swapTokensForExactTokens` with the router as the recipient.
`removeLiquidityETHSupportingFeeOnTransferTokens` then forwards the router's whole BOB balance, including the
doubled part, to the attacker, who sells it to the pair for WBNB. In the first round the attacker pays 29.52 WBNB
for the BOB and sells the doubled amount for 30.99 WBNB.

Funded by a fee-free **100 WBNB DODO flash loan**, the attacker runs the loop **9 times**, repays the 100 WBNB,
and walks away with **~3.008 WBNB** of the pool's genuine liquidity.

---

## Background — what BOBO_BOY does

`BOBO_BOY` ([source](sources/BOBO_BOY_700eE2/BOBO_BOY.sol)) is a vanilla OpenZeppelin-style ERC20 with a custom
fee-on-transfer layer and an anti-bot "Controller" hook:

- **Total supply** `1e30` wei (1,000,000,000,000 BOB at 18 decimals), all minted to the owner in the constructor
  ([:371-384](sources/BOBO_BOY_700eE2/BOBO_BOY.sol#L371-L384)).
- **Fees**: `buyFee = 0%`, `sellFee = 3%`, where "market" means the configured PancakeRouter or the BOB/WBNB pair
  (`isMarket`, [:578-584](sources/BOBO_BOY_700eE2/BOBO_BOY.sol#L578-L584)). Fees route to `marketWallet`.
- **Controller hook**: `_beforeTokenTransfer` calls `_controller.preventBotPurchase(to, amount)` on every buy and
  `_controller.validation(...)` when validation is active ([:564-576](sources/BOBO_BOY_700eE2/BOBO_BOY.sol#L564-L576)).
  The on-chain controller at `0xfa096…` is unverified; in the trace it only emits events / updates timestamps and
  does **not** itself move BOB balances. It isn't the bug, but it is the reason for the `skim` step: it only lets the
  pair "sell" to the router what the pair has "bought" before.

The token's own `_pair` is the BOB/WBNB PancakePair used as the victim pool. The relevant pool state at the fork
block (read from the trace's first `getReserves`/`balanceOf`):

| Parameter | Value |
|---|---|
| Pool BOB reserve (`reserve0`) | `667,942,574,456,166,649,735,833,002,939` (≈ 6.679e29 wei) |
| Pool WBNB reserve (`reserve1`) | `3,043,052,444,337,947,721` (≈ **3.043 WBNB**) |
| `buyFee` / `sellFee` | 0% / 3% |
| flash-loan principal | 100 WBNB (DODO, fee 0) |

---

## The vulnerable code

### 1. `_transfer` — two fee blocks that can both run

[BOBO_BOY.sol:470-503](sources/BOBO_BOY_700eE2/BOBO_BOY.sol#L470-L503):

```solidity
function _transfer(address from, address to, uint256 amount) internal virtual {
    require(from != address(0), "ERC20: transfer from the zero address");
    require(to   != address(0), "ERC20: transfer to the zero address");

    _beforeTokenTransfer(from, to, amount);

    uint256 fromBalance = _balances[from];                 // read once, used by both blocks
    require(fromBalance >= amount, "ERC20: transfer amount exceeds balance");

    if (isExcludedFromFee[from] || isExcludedFromFee[to]) {
        _balances[from] = fromBalance - amount;
        _balances[to]  += amount;
    } else {
        if (isMarket(from)) {                              // "buy"  (pair/router -> user)
            uint fee = takeAFee(amount, buyFee);           // buyFee = 0
            _balances[from]          = fromBalance - amount;
            _balances[to]           += amount - fee;
            _balances[marketWallet] += fee;
        }
        if (isMarket(to)) {                                // "sell" (user -> pair/router) — NOT else-if
            uint fee = takeAFee(amount, sellFee);          // sellFee = 3%
            _balances[from]          = fromBalance - amount; // same value as above: one debit
            _balances[to]           += amount - fee;         // ⚠️ second credit to `to`
            _balances[marketWallet] += fee;
        }
    }

    emit Transfer(from, to, amount);                       // emitted once, regardless of branch math
    _afterTokenTransfer(from, to, amount);
}
```

There are two defects in this function:

1. **The two blocks aren't exclusive.** If `from` is the pair and `to` is the router, both `isMarket(from)` and
   `isMarket(to)` are true. Both blocks write the same value to `_balances[from]`, so the pair is debited once. But
   both blocks **add to `_balances[to]`**, so the router is credited twice. New BOB appears without any mint.
2. **A no-balance-movement path.** When neither `from` nor `to` is excluded and neither is "market", *no* balance
   branch runs at all — `emit Transfer` fires with zero state change (a free phantom transfer). Not the lever used
   here, but the same root mistake: balance updates are gated by partial, non-exhaustive conditions.

### 2. How the attacker gets a pair-to-router transfer

After the attacker has taken the WBNB out of the pair (99.77 WBNB, see the walkthrough), they buy BOB back, but name
the **router** as the recipient ([Bob_exp.sol:88-90](test/Bob_exp.sol#L88-L90)):

```solidity
Router.swapTokensForExactTokens(
    90 * bob_balance / 100, WBNB.balanceOf(address(this)), path, router, block.timestamp
);
Router.removeLiquidityETHSupportingFeeOnTransferTokens(
    address(Bob), 1_000_000_000_000_000_000, 1, 1, address(this), block.timestamp
);
```

The second call burns a very small LP position. At the end the router sends its **whole** BOB balance to the caller,
not only the BOB from the LP tokens. The first round in the trace ([output.txt:1821-1965](output.txt)):

| Quantity | Value |
|---|---|
| WBNB paid for the BOB | `29,522,344,806,369,740,482` (≈ **29.52 WBNB**) |
| BOB that leaves the pair | `566,672,109,328,970,085,094,427,225,019` (≈ 5.667e29) |
| BOB in the router after the LP burn | `1,116,344,142,640,489,327,697,657,690,033` (≈ 1.116e30, **1.97×**) |
| WBNB received for this BOB | `30,988,038,011,057,160,766` (≈ **30.99 WBNB**) |

### 3. What `cakeLP.skim(address(cakeLP))` does

`skim` makes the pair send its surplus BOB to itself ([Bob_exp.sol:78](test/Bob_exp.sol#L78)). Both blocks run here,
too, but this transfer creates **no** BOB. With `from == to`, the second block first overwrites the balance with
`fromBalance - amount`, which removes the credit of the first block. What is left is one debit, one credit and the 3%
fee: the transfer of `628,723,571,470,136,448,393,235,691,983` BOB lowers the pair's balance by
`18,861,707,144,104,093,451,797,070,759` BOB.

The step is needed for the token's anti-bot controller. The controller only lets the pair "sell" to the router what
the pair has "bought", and the transfer from the pair to the pair counts as such a purchase.

---

## Root cause — why it was possible

`BOBO_BOY._transfer` doesn't conserve the token supply:

> For a transfer from one market address to another one, `from` pays `amount` once, but `to` is credited in the buy
> block and again in the sell block. A purchase of BOB with the router as the recipient therefore creates about 97% of
> the bought amount from nothing. Anyone can start such a purchase, and the router hands the BOB to the next caller of
> `removeLiquidityETHSupportingFeeOnTransferTokens`. The pair itself works correctly: it pays WBNB for BOB that it
> really receives, but this BOB was created by the token's mistake.

The design errors behind it:

1. **`if … if` instead of `if … else if`.** Buy and sell handling are not mutually exclusive, so a pair-to-router
   transfer executes both and credits `to` twice.
2. **The router counts as a market address.** The router only passes tokens on. Because `isMarket` also returns true
   for it, an ordinary swap can produce a transfer between two market addresses.
3. **The sum of balances isn't checked anywhere.** `totalSupply` stays the same while `_balances` grows, and no test
   or assertion compares them.

---

## Preconditions

- A BOB/WBNB PancakePair exists with real WBNB liquidity (the prize — ~3 WBNB net here).
- `isMarket` returns true for both the router and the pair, so a pair→router transfer is credited twice. This holds
  for the deployed BOB, and anyone can choose the router as the recipient of a swap.
- The controller lets the pair send the BOB to the router. The attacker's `skim(pair)` takes care of this.
- Working WBNB capital to seed the loop. Fully recovered intra-transaction, hence **flash-loanable**: the PoC borrows
  100 WBNB from a DODO DPP at **zero fee** ([Bob_exp.sol:46](test/Bob_exp.sol#L46)) and repays it at the end
  ([Bob_exp.sol:104](test/Bob_exp.sol#L104)).
- No oracle/TWAP and no per-tx reserve-impact cap on the pair (standard PancakePair) — true by construction.

---

## Attack walkthrough (with on-chain numbers from the trace)

The pair's `token0 = BOB`, `token1 = WBNB`, so `reserve0 = BOB`, `reserve1 = WBNB`. All figures below are taken
directly from `Sync` / `Swap` / `balanceOf` lines in [output.txt](output.txt). The body runs inside
`DPPFlashLoanCall`, the DODO flash-loan callback ([Bob_exp.sol:51-105](test/Bob_exp.sol#L51-L105)).

| # | Step (PoC line) | What happens | Pool BOB reserve0 | Pool WBNB reserve1 |
|---|---|---|---:|---:|
| 0 | **Flash loan** ([:46](test/Bob_exp.sol#L46)) | Borrow **100 WBNB** from DODO (fee 0) | 667,942,574,…e29 | 3.043 |
| 1 | **Seed buy** ([:60-62](test/Bob_exp.sol#L60-L62)) | Swap `2e13` WBNB → `4.379e24` BOB to attacker | 667,938,195,…e29 | 3.043 |
| 2 | **Add liquidity** ([:64-69](test/Bob_exp.sol#L64-L69)) | `quote` WBNB + BOB → `cakeLP.mint(attacker)` (gets `9.016e18` LP) | 667,942,443,…e29 | 3.043 |
| 3 | **Loop ×9** ([:72-102](test/Bob_exp.sol#L72-L102)) | Per iteration: buy BOB → push BOB to pair → `skim(pair)` (satisfies the controller) → `swap` the WBNB out again → **buy BOB for the router** (credited twice) → `removeLiquidityETH…` forwards it → sell the doubled BOB | grows | shrinks |
| 3a | Iteration 0, buy ([:73-75](test/Bob_exp.sol#L73-L75)) | Swap `~99.99e18` WBNB → `6.481e29` BOB to attacker | 19,773,812,…e28 | 103.04 |
| 3b | Iteration 0, push+skim ([:77-78](test/Bob_exp.sol#L77-L78)) | Send the 6.481e29 BOB to the pair, then `skim(pair)`. The pair now holds 6.296e29 BOB, and the difference to `reserve0` is the BOB that the attacker has just sent (minus fees) | 19,773,812,…e28 | 103.04 |
| 3c | Iteration 0, swap back ([:82](test/Bob_exp.sol#L82)) | `cakeLP.swap(0, 99.77e18, attacker)`: an ordinary sale of this BOB for **99.77 WBNB**. The attacker is back where they started, minus fees | 629,635,677,…e29 | 3.272 |
| 3d | Iteration 0, buy for the router ([:88-90](test/Bob_exp.sol#L88-L90)) | Pay 29.52 WBNB for 5.667e29 BOB, recipient = router. **The router is credited 1.116e30 BOB** | 6.296e28 | 32.79 |
| 3e | Iteration 0, collect and sell ([:91-100](test/Bob_exp.sol#L91-L100)) | `removeLiquidityETHSupportingFee…` forwards the 1.116e30 BOB to the attacker, who sells it for 30.99 WBNB. They now have **101.24 WBNB** instead of 99.99996 | 1.146e30 | 1.806 |
| 4 | **Repay** ([:104](test/Bob_exp.sol#L104)) | `WBNB.transfer(dodo, 100e18)` repays the flash loan | — | — |
| 5 | **Settle** ([:48](test/Bob_exp.sol#L48)) | Attacker WBNB balance logged | — | — |

**Where the profit of a round comes from:** 99.77 (step 3c) − 29.52 (step 3d) + 30.99 (step 3e) = 101.24 WBNB. The
large swaps in 3a and 3c only move the attacker's own money into the pair and out again. The gain is the difference
between 29.52 and 30.99 WBNB: the attacker buys 5.667e29 BOB and sells 1.116e30 BOB. In the first round this takes
about 1.24 WBNB net out of the pair, whose WBNB falls from 3.043 to 1.806.

### Profit accounting (WBNB)

| Item | Amount (WBNB) |
|---|---:|
| Flash loan borrowed (DODO) | 100.000000 |
| Flash loan repaid (DODO) | −100.000000 |
| **Net retained from the pool over 9 loop iterations** | **+3.008217** |
| **Attacker WBNB balance at end** (`log_named_decimal_uint`, [output.txt:1599](output.txt)) | **3.008216838352024283** |

The attacker started and ended with zero of their own capital (DODO principal repaid in full); the **3.008217 WBNB**
is pure extraction of the BOB/WBNB pool's genuine liquidity. PoC header rounds this to "~3 BNB".

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker contract"
    participant D as "DODO DPP"
    participant R as "PancakeRouter"
    participant P as "BOB/WBNB Pair (cakeLP)"
    participant T as "BOBO_BOY token"

    A->>D: flashLoan(100 WBNB, fee 0)
    D-->>A: DPPFlashLoanCall(100 WBNB)

    rect rgb(227,242,253)
    Note over A,T: Seed
    A->>R: swap 2e13 WBNB -> BOB (to attacker)
    A->>P: transfer WBNB + BOB, then mint() (get LP)
    end

    rect rgb(255,243,224)
    Note over A,T: Loop x9
    A->>R: buy BOB with all WBNB (to attacker)
    A->>T: transfer BOB -> pair
    A->>P: skim(pair)
    Note over T: pair -> pair: only the 3% fee is lost<br/>the controller records a purchase by the pair
    A->>P: swap(0, ~99.77 WBNB out, to attacker)
    Note over P: ordinary swap of the BOB sent before
    A->>R: swapTokensForExactTokens(recipient = router), pay 29.52 WBNB
    P->>T: transfer 5.667e29 BOB to the router
    Note over T: pair -> router: BOTH blocks run<br/>=> router credited 1.116e30 BOB
    A->>R: removeLiquidityETHSupportingFeeOnTransferTokens
    R-->>A: the whole BOB balance of the router
    A->>R: sell the doubled BOB for 30.99 WBNB
    end

    rect rgb(232,245,233)
    Note over A,D: Settle
    A->>D: transfer 100 WBNB (repay)
    Note over A: Net +3.008 WBNB retained
    end
```

### Pool state evolution (one loop iteration)

```mermaid
flowchart TD
    S0["Iter start (post seed)<br/>reserve0 BOB ~6.68e29 | reserve1 WBNB ~3.04<br/>balanceOf(pair) == reserve0"]
    S1["After buy BOB<br/>reserve0 ~1.977e28 | reserve1 ~103.04<br/>(attacker swapped ~100 WBNB in)"]
    S2["After transfer BOB to pair + skim(pair)<br/>balanceOf(pair) ~6.296e29<br/>(the attacker's own BOB, minus fees)"]
    S3["After swap(0, ~99.77 WBNB out)<br/>reserve0 ~6.296e29 | reserve1 ~3.27<br/>attacker holds ~99.77 WBNB"]
    S4["After buying BOB for the router<br/>pair pays 5.667e29 BOB, gets 29.52 WBNB<br/>router is credited 1.116e30 BOB"]
    S5["After removeLiquidity + sale<br/>reserve0 ~1.146e30 | reserve1 ~1.81<br/>attacker holds ~101.24 WBNB"]

    S0 -->|"buy BOB with WBNB"| S1
    S1 -->|"push BOB + skim<br/>(satisfies the controller)"| S2
    S2 -->|"swap out WBNB<br/>(ordinary swap)"| S3
    S3 -->|"buy BOB, recipient = router<br/>(credited twice)"| S4
    S4 -->|"forward and sell<br/>the doubled BOB"| S5
    S5 -->|"repeat 9x"| S0

    style S4 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S5 fill:#c8e6c9,stroke:#2e7d32
```

### The flaw inside `_transfer`

```mermaid
flowchart TD
    Start(["_transfer(from, to, amount)"]) --> Snap["fromBalance = _balances[from]"]
    Snap --> Excl{"from or to fee-excluded?"}
    Excl -- yes --> Normal["_balances[from] -= amount<br/>_balances[to] += amount  (correct)"]
    Excl -- no --> Buy{"isMarket(from)?  (a buy)"}
    Buy -- yes --> BuyB["_balances[from] = fromBalance - amount<br/>_balances[to] += amount - buyFee"]
    Buy -- no --> Sell
    BuyB --> Sell{"isMarket(to)?  (a sell) — NOT else-if"}
    Sell -- "yes, AND from was also market" --> Double["_balances[from] = fromBalance - amount  (same value: one debit)<br/>⚠️ _balances[to] += amount - sellFee  (SECOND credit to `to`)"]
    Sell -- "no, neither market" --> Phantom["⚠️ no balance branch runs<br/>emit Transfer with ZERO state change"]
    Double --> Broken(["pair -> router: router gets ~1.97x<br/>=> new BOB is sold for the pair's WBNB"])

    style Double fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Phantom fill:#fff3e0,stroke:#ef6c00
    style Broken fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Remediation

1. **Make the fee branches mutually exclusive and snapshot-safe.** Use a single accounting block:
   compute the fee from the actual buy/sell context once, then perform exactly one debit and one credit. Never run
   both a buy and a sell branch in the same call.
   ```solidity
   uint256 fee = isExcludedFromFee[from] || isExcludedFromFee[to]
       ? 0
       : isMarket(from) ? takeAFee(amount, buyFee)
       : isMarket(to)   ? takeAFee(amount, sellFee)
       : 0;
   _balances[from] -= amount;                 // single debit, on current balance
   _balances[to]   += amount - fee;           // single credit
   if (fee > 0) _balances[marketWallet] += fee;
   ```
2. **Cover the fall-through.** Ensure the function debits/credits on *every* path (the current code does nothing
   when neither party is excluded nor "market"). The simplest fix is the single-block form above, which always moves
   `amount`.
3. **Conserve supply.** Add an invariant test that `sum(_balances)` is unchanged by any transfer (and equals
   `totalSupply()`), and fuzz `transfer`/`transferFrom` with `from`/`to ∈ {pair, router, user, marketWallet}` to
   catch double-credit/no-op paths.
4. **Keep custom transfer logic small.** A pair can't notice that a token creates balances. If custom transfer logic is required, reuse a
   battle-tested ERC20 base and confine fee handling to a small, exhaustively-tested wrapper.
5. **Don't treat the router as a market address.** The router only passes tokens on. If `isMarket` returns true for
   the pair alone, a normal swap can't produce a transfer between two market addresses. (This isn't enough on its own:
   the two blocks should still be exclusive.)

---

## Fix

**Charge one fee and move the balance exactly once per transfer.** `_transfer()` now picks a
single fee (the buy fee if `from` is a market address, else the sell fee if `to` is) and then
debits `from` and credits `to` once, on every non-excluded path. Nothing else changes: same
storage layout, same interface, same fee values.

```diff
         } else {
+            uint fee = 0;
             if (isMarket(from)){
-                uint fee = takeAFee(amount, buyFee);
-                _balances[from] = fromBalance - amount;
-                _balances[to] += amount - fee;
-                _balances[marketWallet] += fee;
+                fee = takeAFee(amount, buyFee);
+            } else if (isMarket(to)){ // FIX: a transfer is a buy OR a sell, never both
+                fee = takeAFee(amount, sellFee);
             }
-            if (isMarket(to)){
-                uint fee = takeAFee(amount, sellFee);
-                _balances[from] = fromBalance - amount;
-                _balances[to] += amount - fee;
-                _balances[marketWallet] += fee;
-            }
+            // FIX: exactly one debit and one credit on every path (also wallet-to-wallet)
+            _balances[from] = fromBalance - amount;
+            _balances[to] += amount - fee;
+            _balances[marketWallet] += fee;
         }
```

**Why it stops the exploit.** The BOB that pays for the drain is created when the pair sends BOB
to the **router**: both are market addresses, so the original code ran both blocks and credited
the router `amount + (amount − 3%)`, about 1.97× what the pair lost.
`swapTokensForExactTokens(..., router, ...)` and `removeLiquidityETHSupportingFeeOnTransferTokens`
then forward that doubled balance to the attacker, who sells it back for more WBNB than it put in
(101.24 WBNB after the first round). With the fix the router is credited exactly what the pair
sent (5.836e29 BOB in the first round), so every round only pays fees: the attacker holds 99.76,
99.51, 99.25 and then 98.98 WBNB. In the fifth round the exploit asks the pair for WBNB as if 96%
of its BOB balance were fresh input, but only 95.9% is above the reserve, so `PancakePair.swap`
reverts with `Pancake: K` and the whole flash-loan transaction unwinds. The pair keeps its
3.043 WBNB.

**Provenance.** No post-mortem, fix commit or fixed redeploy of BOBO_BOY was found (the
DeFiHackLabs entry has no analysis links), so this is a derived fix: remediation items 1 and 2
above, written as a minimal edit of the verified source. It also fixes the fall-through path, so
a wallet-to-wallet transfer now moves the tokens instead of only emitting `Transfer`.

**Verified with Foundry.** The patched source ([patch/src/BOBO_BOY.sol](patch/src/BOBO_BOY.sol))
is compiled with the on-chain contract's exact compiler settings (v0.8.19, optimizer off) and
etched over the live token at the fork block
([patch/runtime/](patch/runtime/0x700ee24c350739e323dcf6a50ae3e7a3329c86ae.hex)).
[test/Bob_patch.sol](test/Bob_patch.sol) deploys the unchanged exploit contract from
[test/Bob_exp.sol](test/Bob_exp.sol) against both versions:

```bash
_shared/run_poc.sh 2023-12-Bob_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPool` (control, original code) | PASS: attacker keeps 3.008216838352024283 WBNB; pair WBNB 3.043 → 0.035 |
| `test_vulnerable_pairToRouterDoubleCredit` (control, original code) | PASS: pair pays out 1.0102e28 BOB, router is credited 1.9902e28 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `testExploit()` reverts; attacker 0 WBNB, pair keeps 3.043052444337947721 WBNB and all its BOB |
| `test_patched_pairToRouterConservesBalances` (same pair-to-router buy) | PASS: router credited exactly the 1.0102e28 BOB the pair paid out |
| `test_patched_buyTransferSellStillWork` (token still works) | PASS: buy has no fee, wallet-to-wallet transfer moves the tokens, sell sends 3% to `marketWallet` and 97% to the pair |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops on the single credit to the router in
the first round's `swapTokensForExactTokens`.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo fails to whole-compile under
`forge test`):

```bash
_shared/run_poc.sh 2023-12-Bob_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block `34,428,627`, Dec 2023). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block; pruned public RPCs fail with
  `header not found` / `missing trie node`.
- Result: `[PASS] testExploit()` with the attacker holding **3.008216838352024283 WBNB** after repaying the flash loan.

Expected tail:

```
[PASS] testExploit() (gas: 3599239)
Logs:
  [End] Attacker BNB balance after exploit: 3.008216838352024283

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Vulnerable BOBO_BOY source: [sources/BOBO_BOY_700eE2/BOBO_BOY.sol](sources/BOBO_BOY_700eE2/BOBO_BOY.sol).
Victim PancakePair: [sources/PancakePair_7CafdA/PancakePair.sol](sources/PancakePair_7CafdA/PancakePair.sol).
The `0xfa096…` controller is unverified on BscScan and is not the source of the bug.*

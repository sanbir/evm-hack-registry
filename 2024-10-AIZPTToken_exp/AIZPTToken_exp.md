# AIZPT314 Exploit — Sellers Are Also Paid for the Half of Their Tokens That Is Burned

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/logic/incorrect-accounting · vuln/defi/flash-loan-attack

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated
> PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [AIZPT314.sol](sources/AIZPT314_Be779D/AIZPT314.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **34.88564338 WBNB** (~$20K USD at the time) drained from the AIZPT314 token's own liquidity |
| **Vulnerable contract** | `AIZPT314` — [`0xBe779D420b7D573C08EEe226B9958737b6218888`](https://bscscan.com/address/0xBe779D420b7D573C08EEe226B9958737b6218888#code) |
| **Victim "pool"** | The token contract itself — it *is* the AMM (self-contained ERC-314 model). The 43.99 BNB it held was the prize. |
| **Flash-loan source** | PancakeSwap V3 pool `0x36696169C63e42cd08ce11f5deeBbCeBae652050` (USDT/WBNB), flashed 8000 WBNB |
| **Attacker EOA** | [`0x3026c464d3bd6ef0ced0d49e80f171b58176ce32`](https://bscscan.com/address/0x3026c464d3bd6ef0ced0d49e80f171b58176ce32) |
| **Attacker contract** | [`0x8408497c18882bfb61be9204cfff530f4ee18320`](https://bscscan.com/address/0x8408497c18882bfb61be9204cfff530f4ee18320) (PoC re-deploys an equivalent `AttackerC`) |
| **Attack tx** | [`0x5e694707337cca979d18f9e45f40e81d6ca341ed342f1377f563e779a746460d`](https://bscscan.com/tx/0x5e694707337cca979d18f9e45f40e81d6ca341ed342f1377f563e779a746460d) |
| **Chain / block / date** | BSC / 42,846,998 / 2024-10-05 09:33 UTC |
| **Compiler** | Solidity v0.8.18, optimizer 200 runs |
| **Bug class** | Wrong price formula in `sell()`: the seller is paid for all tokens, but only half of them enter the reserve |

---

## TL;DR

AIZPT314 is a token that is also its own exchange. When you sell, half of your tokens go to the reserve and the other half is burned. But the contract paid for both halves. So each sell took too much BNB out of the reserve. The attacker bought a large amount and sold it in 199 small parts, and each part took a little more than it should.

1. The attacker borrows 8,000 WBNB and buys **805,227,658 AIZPT** ([output.txt:22](output.txt),
   [output.txt:42](output.txt)).
2. They sell 3,837,275 AIZPT, **199 times**. The first sell alone pays 2,431.87 BNB ([output.txt:50-55](output.txt)).
3. They receive **8,038.99 BNB** in total ([output.txt:2239](output.txt)), repay 8,004.1 WBNB
   ([output.txt:2244](output.txt)) and keep **34.89 WBNB** ([output.txt:6](output.txt)).

---

## Background — what AIZPT314 does

The token follows a pattern called ERC-314. There is no separate trading pair. The token contract holds BNB and tokens
itself:

- **Buy:** send BNB to the contract.
- **Sell:** send tokens to the contract.

An exchange like this must follow one rule. Multiply the BNB reserve by the token reserve. After a trade this product must
not be smaller than before. If it becomes smaller, the trader got too much.

Both directions have a 50% fee:

| | Fee |
|---|---|
| Buy | half of the bought tokens go to a fee wallet |
| Sell | half of the sold tokens are burned |

Before the attack the contract had 43.99 BNB and 1,619,310,758 AIZPT.

---

## The vulnerable code

```solidity
function sell(uint256 sell_amount) internal {
    uint256 ethAmount = (sell_amount * address(this).balance)
                      / (_balances[address(this)] + sell_amount);     // ⚠️ price for ALL tokens
    ...
    uint256 swap_amount = sell_amount * 50 / 100;
    uint256 burn_amount = sell_amount - swap_amount;

    _transfer(msg.sender, address(this), swap_amount);                // only half enters the reserve
    _transfer(msg.sender, address(0), burn_amount);                   // half is burned
    payable(msg.sender).transfer(ethAmount);
}
```
([AIZPT314.sol:185-202](sources/AIZPT314_Be779D/AIZPT314.sol#L185-L202))

The formula in the first line is the normal one, but only if all of `sell_amount` enters the reserve.

---

## Root cause — why it was possible

**`sell()` pays for 100% of the tokens and receives 50%.** The sell fee exists only on paper: the tokens are burned, but
the seller doesn't get less BNB. The reserve pays for it.

The first sell shows it:

| | BNB reserve | Token reserve | Product |
|---|---:|---:|---:|
| Before | 8,043.99 | 8,855,441 | 7.12 × 10¹⁰ |
| After | 5,612.12 | 10,774,079 | 6.05 × 10¹⁰ |

The product fell by 15%. A correct sell of the same tokens pays about 1,432 BNB, not 2,432 BNB.

Many small sells are worse for the contract than a big one. If the attacker had sold the same tokens at once, they would
get about 7,952 BNB by our calculation. This is not enough to repay the loan. With 199 parts the reserve pays too much
199 times.

### What is not the cause

- **`buy()` takes tokens from the reserve twice.** The code makes two transfers: one half to the buyer, one half to the fee
  wallet ([output.txt:42-43](output.txt)). Together they are exactly the amount that the formula allows. The product was
  7.12 × 10¹⁰ before the purchase and the same after it. The buyer simply pays a 50% fee.
- **`buy()` uses a balance that includes the buyer's BNB.** This is also correct. The normal formula divides by the reserve
  *plus* the payment.
- **The token reserve fell by 99% after the purchase.** This is what a purchase for 8,000 BNB does to a pool with 44 BNB.
  A correct `sell()` would undo it, and the attacker would lose the fees.

---

## Preconditions

- Trading is open. It was.
- Capital for one large purchase. It comes back in the same transaction, so a flash loan is enough.
- No limit on the number or size of sells.

---

## Step-by-step attack walkthrough (with on-chain numbers from the trace)

| # | Step | BNB in the contract | AIZPT in the contract | Trace |
|---|---|---:|---:|---|
| 0 | Start | 43.99 | 1,619,310,758 | |
| 1 | Flash loan of 8,000 WBNB, changed to BNB | 43.99 | 1,619,310,758 | [output.txt:22-34](output.txt) |
| 2 | Buy: 805,227,658 to the attacker and the same to the fee wallet | 8,043.99 | 8,855,441 | [output.txt:41-43](output.txt) |
| 3 | Sell 1: 2,431.87 BNB | 5,612.12 | 10,774,079 | [output.txt:50-55](output.txt) |
| 4 | Sell 2: 1,473.87 BNB | 4,138.25 | 12,692,716 | [output.txt:61-66](output.txt) |
| 5 | Sell 3: 960.65 BNB | 3,177.60 | 14,611,354 | [output.txt:72-77](output.txt) |
| … | 196 more sells. The last one pays 0.05 BNB | **5.00** | 390,664,304 | [output.txt:2233](output.txt) |
| 6 | Change 8,038.99 BNB to WBNB | | | [output.txt:2239](output.txt) |
| 7 | Repay 8,004.1 WBNB | | | [output.txt:2244](output.txt) |

### Profit accounting (WBNB)

| Item | Amount |
|---|---:|
| Paid for the purchase | −8,000.00 |
| Received from 199 sells | +8,038.99 |
| Flash loan fee | −4.10 |
| **Profit** | **+34.89** |

The contract lost 38.99 of its 43.99 BNB.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant V as PancakeSwap V3
    participant T as AIZPT314

    V->>A: flash loan 8,000 WBNB
    A->>T: buy for 8,000 BNB
    T-->>A: 805M AIZPT
    loop 199 times
        A->>T: sell 3.84M AIZPT
        Note over T: 1.92M to the reserve, 1.92M burned
        T-->>A: BNB for all 3.84M
    end
    A->>V: repay 8,004.1 WBNB
    Note over A: 34.89 WBNB left
```

### Where the extra BNB comes from

```mermaid
flowchart TD
    S["Sell 3.84M AIZPT"] --> H1["1.92M enter the reserve"]
    S --> H2["1.92M are burned"]
    H1 --> P["Paid: BNB for 3.84M"]
    H2 --> P
    H1 --> C["Fixed code: BNB for 1.92M"]
    P --> L["BNB x AIZPT gets smaller<br/>with every sell"]
    C --> K["BNB x AIZPT doesn't fall"]

    style P fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style L fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style C fill:#c8e6c9,stroke:#2e7d32
    style K fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Pay only for the tokens that enter the reserve.** Calculate the fee first, then the price.
2. **Check the product after each trade.** `BNB × tokens` must not fall. This one check catches every mistake of this kind.
3. **Test many small trades.** A test that buys once and sells in 200 parts must end with a loss for the trader.
4. **Let the user set a minimum output.** `buy` and `sell` have no such limit. This didn't cause the hack, but users are not
   protected from bad prices.
5. **Use a tested exchange.** Writing your own exchange inside a token is a big risk.

---

## Fix

**Pay a seller only for the tokens that enter the reserve.** `sell()` now prices the trade on
`swap_amount`, the half of the sold tokens that goes back into the reserve, instead of on the whole
`sell_amount` (the other half is burned, so it never backs the payout). The burned half becomes the
seller's fee, just as the buy fee already comes out of the buyer's tokens. The `getAmountOut()` sell
quote is changed to match. No storage, interface, constructor or `buy()` change.

```diff
     if (_buy) {
       return ((value * reserveToken) / (reserveETH + value)) / 2;
     } else {
-      return (value * reserveETH) / (reserveToken + value);
+      return ((value * 50 / 100) * reserveETH) / (reserveToken + value * 50 / 100);
     }
   }
 
   function sell(uint256 sell_amount) internal {
     require(tradingEnable, 'Trading not enable');
 
-    uint256 ethAmount = (sell_amount * address(this).balance) / (_balances[address(this)] + sell_amount);
+    uint256 swap_amount = sell_amount * 50 / 100;
+    uint256 burn_amount = sell_amount - swap_amount;
+    // Price only the half that enters the reserve; the burned half is the seller's fee.
+    uint256 ethAmount = (swap_amount * address(this).balance) / (_balances[address(this)] + swap_amount);
 
     require(ethAmount > 0, 'Sell amount too low');
     require(address(this).balance >= ethAmount, 'Insufficient ETH in reserves');
 
-    uint256 swap_amount = sell_amount * 50 / 100;
-    uint256 burn_amount = sell_amount - swap_amount;
-
     _transfer(msg.sender, address(this), swap_amount);
     _transfer(msg.sender, address(0), burn_amount);
```

**Why it stops the exploit.** The old `sell()` paid `sell_amount × B / (R + sell_amount)`, the
constant-product output for putting all of `sell_amount` into the reserve, but only half went in.
Every sell therefore lowered the product `B × R`, and splitting the dump into 199 small sells
compounded that until the BNB was gone. With the fix every sell keeps `B × R` from falling, so the
cornering buy and the 199 sells are an ordinary round trip through a constant-product pool with a
50% fee each way. The same attack gets back 7,861.65 BNB for its 8000 BNB buy, cannot repay the
8,004.1 WBNB flash loan, and the whole transaction reverts in the WBNB repayment transfer:
AIZPT314 keeps its 43.99 BNB.

**Provenance.** Derived. No fix commit, patched redeploy or team response was found. The
[Verichains post-mortem](https://blog.verichains.io/p/aizpt-token-hack-analysis) blames a mismatch
between the buy formula (which it calls Uniswap V2's `quote`) and the sell formula (`getAmountOut`).
The buy side is in fact already `getAmountOut`: `receive()` runs after `msg.value` is credited, so
`address(this).balance` is the pre-trade BNB reserve plus `msg.value`, and `buy()` leaves `B × R`
exactly unchanged. The 50% buy fee only splits the output between the buyer and `feeReceiver`. So the reserve dropping to 8,855,441 AIZPT
is the correct constant-product result for an 8000 BNB buy, and the pool is broken by the unbacked
half in `sell()`. Excluding `msg.value` from the buy denominator would make
`buy()` overpay, so the patch keeps it.

**Verified with Foundry.** The patched source ([patch/src/AIZPT314.sol](patch/src/AIZPT314.sol)) is
compiled with the on-chain contract's exact compiler settings and etched over the live AIZPT314 at
the fork block ([patch/runtime/](patch/runtime/0xbe779d420b7d573c08eee226b9958737b6218888.hex)).
[test/AIZPTToken_patch.sol](test/AIZPTToken_patch.sol) runs the PoC's `AttackerC` against both
versions (deployed with CREATE2, because the fork state already holds code at the plain CREATE
address):

```bash
_shared/run_poc.sh 2024-10-AIZPTToken_exp --match-path test/AIZPTToken_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsBnbReserve` (control, original code) | PASS: attacker keeps 34.885643380696052125 WBNB; AIZPT314's BNB falls from 43.99 to 5.00 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts; AIZPT314 keeps 43.989751682608782922 BNB and its token reserve, attacker gets 0 WBNB |
| `test_patched_cornerAndDumpLosesMoney` (same buy and 199 sells, own capital) | PASS: 805,227,658.71 AIZPT for 8000 BNB, 7,861.65 BNB back; no sell lowers `B × R`; the pool ends with 182.34 BNB |
| `test_patched_buyAndSellStillWork` (token still trades) | PASS: a 1 BNB buy pays what `getAmountOut` quotes; selling it back pays the quoted 0.2542 BNB and burns the other half |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `sell()`. "Go to the fix" stops on the first sell's new pricing line;
the walkthrough ends at the flash-loan repayment that now fails.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail to compile under a single `forge test` build):

```bash
_shared/run_poc.sh 2024-10-AIZPTToken_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 42,846,997). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block; the default
  OnFinality public endpoint rate-limits (HTTP 429) and was swapped out.
- Result: `[PASS] testPoC()` with `Final balance in wBNB : 34885643380696052125` (= 34.8856 WBNB).

Expected tail:

```
Ran 1 test for test/AIZPTToken_exp.sol:AIZPTToken_exp
[PASS] testPoC() (gas: 4112450)
  Final balance in wBNB : 34885643380696052125

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: SlowMist Hacked / DeFiHackLabs — AIZPT (ERC-314), BSC, 2024-10-05, ~34.88 BNB (~$20K).
PoC author: [rotcivegaf](https://twitter.com/rotcivegaf).*

# OMPxContract Exploit — Unsold Tokens Make the Price Too Low, So Buying and Selling Back Pays 37%

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/logic/incorrect-accounting

> One-line: a thinly-funded internal "market-maker" prices its OMPX token off its own ETH-balance/total-supply, and because a single `purchase` retains most of the buyer's ETH into that balance, the immediately-following `buyBack` quotes a *higher* per-token price than the purchase did — so buying the whole token pool and instantly selling it back nets free ETH, repeated until the reserve is empty.

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [OMPxContract.sol](sources/OMPxContract_09A801/OMPxContract.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **4.372869914943298 ETH** (~$11,527 at the time) — the entire ETH reserve of `OMPxContract` |
| **Vulnerable contract** | `OMPxContract` — [`0x09A80172ED7335660327cD664876b5df6FE06108`](https://etherscan.io/address/0x09A80172ED7335660327cD664876b5df6FE06108#code) |
| **Victim / pool** | `OMPxContract` itself (it is its own ETH↔OMPX market-maker); OMPX token = [`0x633B041C41f61D04089880D7B5C7ED0F10fF6f85`](https://etherscan.io/address/0x633B041C41f61D04089880D7B5C7ED0F10fF6f85) |
| **Attacker EOA** | [`0x40d115198d71cab59668b51dd112a07d273d5831`](https://etherscan.io/address/0x40d115198d71cab59668b51dd112a07d273d5831) |
| **Attacker contract** | [`0xfaddf57d079b01e53d1fe3476cc83e9bcc705854`](https://etherscan.io/address/0xfaddf57d079b01e53d1fe3476cc83e9bcc705854) |
| **Attack tx** | [`0xd927843e30c6b2bf43103d83bca6abead648eac3cad0d05b1b0eb84cd87de9b6`](https://app.blocksec.com/explorer/tx/eth/0xd927843e30c6b2bf43103d83bca6abead648eac3cad0d05b1b0eb84cd87de9b6) |
| **Chain / block / date** | Ethereum mainnet / fork at 20,468,779 (`20_468_780 - 1`) / August 2024 |
| **Funding** | Balancer Vault flash loan (100 WETH, 0 fee) — only used as transient working capital |
| **Compiler** | OMPxContract & OMPxToken: Solidity **v0.4.21**, optimizer 200 runs |
| **Bug class** | Wrong price formula: the reserve is divided by all tokens, including the contract's own unsold stock |

---

## TL;DR

OMPxContract sold its own token for ETH and bought it back. The price was the contract's ETH divided by all OMPX tokens. But 79% of these tokens were still unsold and sat in the contract itself, so the price was far too low. After somebody bought them, each token gave a right to a part of all the ETH. The attacker bought the whole stock and sold it back for 37% more, seven times in a row.

1. The attacker borrows 100 WETH ([output.txt:24](output.txt)).
2. They buy all **1,799,614 OMPX** that the contract holds. They pay **6.77 ETH** ([output.txt:59](output.txt)).
3. They sell the same tokens back and receive **9.29 ETH** ([output.txt:80](output.txt)). The profit of this round is
   2.52 ETH.
4. After seven rounds they have **4.37 ETH** of the contract's 5.70 ETH.

---

## Background — what OMPxContract does

The contract is a small shop for its own token. The base price is:

```
base price = ETH in the contract ÷ number of OMPX tokens
```

| Action | Price |
|---|---|
| Sell to the contract (`buyBack`) | the base price |
| Buy from the contract (`purchase`) | the base price × 1.5 for a large order (more for a small one) |

One ninth of each payment is a fee for the project and is not counted as ETH in the contract.

The idea is good: a buyer pays 50% more than a seller receives, so nobody should win by buying and selling at once. The
contract also has its own stock of tokens. A buyer gets tokens from the stock first, and new tokens are created only if
the stock is too small.

State before the attack:

| | |
|---|---:|
| ETH in the contract | 5.6955 |
| All OMPX tokens | 2,269,323 |
| Unsold stock in the contract | 1,799,614 (79%) |
| Tokens that users really hold | 469,709 |

---

## The vulnerable code

### 1. The price counts unsold tokens

```solidity
function getBuyBackPrice(uint256 buyBackValue) public view returns(uint256 price_) {
    ...
    uint256 tokens = token.totalSupply();              // ⚠️ includes the contract's own stock
    if (buyBackValue > 0) {
        eth = address(this).balance.sub(buyBackValue); // without the ETH of the current buyer
    } else {
        eth = address(this).balance;
    }
    return (eth.sub(feeBalance)).mul(1e18).div(tokens);
}
```
([OMPxContract.sol:347-359](sources/OMPxContract_09A801/OMPxContract.sol#L347-L359))

### 2. The stock is sold at this price

```solidity
uint256 availableTokens = token.balanceOf(this);
if (availableTokens < tokensWuiAvailableByCurrentPrice) {
    ... // create new tokens only if the stock is too small
}
token.safeTransfer(msg.sender, tokensWuiAvailableByCurrentPrice);
```
([OMPxContract.sol:397-403](sources/OMPxContract_09A801/OMPxContract.sol#L397-L403))

### 3. `buyBack` pays any holder

```solidity
uint currentPrice = getBuyBackPrice(0);
uint256 totalPrice = tokensToBuyBack.mul(currentPrice).div(1e18);
```
([OMPxContract.sol:422-426](sources/OMPxContract_09A801/OMPxContract.sol#L422-L426))

---

## Root cause — why it was possible

**The price divides the ETH by all tokens, but only 21% of the tokens belong to users.** Tokens in the contract's own
stock can't be sold to the contract, so they have no right to the ETH. The price should use only the 469,709 tokens that
users hold. This price would be about 4.8 times higher.

A new buyer pays the low price and then has the same rights as every other holder.

The numbers of the first round:

| | |
|---|---:|
| ETH in the contract | 5.6955 |
| The attacker pays 1.5 × (79% of this ETH) | 6.7743 |
| One ninth of the payment is the fee | −0.7527 |
| ETH that counts now | 11.7167 |
| The attacker sells back: 79% of it | **9.2914** |

They paid 1.5 times 79% of the *old* reserve and received 79% of the *new* reserve, which includes their own payment. In
general, a buyer of the share `x` of all tokens gets back `1/1.5 + (8/9)·x` of the payment. For `x` = 0.793 this is
1.37. If the stock were less than 37.5% of all tokens, the round trip would lose money.

### What is not the cause

- **`purchase` subtracts `msg.value` and `buyBack` doesn't.** This looks like a difference between the two functions, but
  it is correct. During `purchase`, the buyer's ETH is already in the contract and must not raise the price. During
  `buyBack`, nobody sent ETH. Both functions use the reserve before the trade.
- **The flash loan.** The attack needs only about 6.8 ETH in the first round, and all of it comes back.

---

## Preconditions

- A large unsold stock in the contract (more than 37.5% of all tokens).
- Some ETH in the contract.
- 100 ETH in the caller's hands: the contract wants `msg.value` to cover `tokens × maxPrice`. The rest is returned.

---

## Attack walkthrough (ground-truth numbers from the trace)

Each round is the same: buy the full stock, sell it back.

| Round | Paid (ETH) | Received (ETH) | Profit (ETH) | ETH left in the contract | Trace |
|---|---:|---:|---:|---:|---|
| 1 | 6.7743 | 9.2914 | **2.5171** | 3.1784 | [output.txt:59](output.txt), [output.txt:80](output.txt) |
| 2 | 2.8847 | 3.9566 | **1.0719** | 2.1065 | [output.txt:104](output.txt), [output.txt:125](output.txt) |
| 3 | 1.2284 | 1.6849 | **0.4564** | 1.6500 | [output.txt:149](output.txt), [output.txt:170](output.txt) |
| 4 | 0.5231 | 0.7175 | **0.1944** | 1.4557 | [output.txt:194](output.txt), [output.txt:215](output.txt) |
| 5 | 0.2228 | 0.3055 | **0.0828** | 1.3729 | [output.txt:239](output.txt), [output.txt:260](output.txt) |
| 6 | 0.0949 | 0.1301 | **0.0352** | 1.3376 | [output.txt:284](output.txt), [output.txt:305](output.txt) |
| 7 | 0.0404 | 0.0554 | **0.0150** | 1.3226 | [output.txt:329](output.txt), [output.txt:350](output.txt) |

The profit gets smaller because the contract has less ETH in each round.

---

## Profit / loss accounting (ETH)

| Item | ETH |
|---|---:|
| ETH in the contract before | 5.6955 |
| ETH in the contract after | 1.3226 |
| **Profit of the attacker** | **4.372869914943298** ([output.txt:384](output.txt)) |
| Flash loan fee | 0 |

The remaining 1.32 ETH is mostly the project's own fee from these seven purchases.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant B as Balancer
    participant C as OMPxContract

    B->>A: flash loan 100 WETH
    loop 7 times
        A->>C: purchase the full stock, send 100 ETH
        Note over C: price = ETH / ALL tokens
        C-->>A: 1,799,614 OMPX and the unused ETH
        A->>C: buyBack the same tokens
        Note over C: the attacker now owns 79% of all tokens
        C-->>A: 79% of the ETH, with their own payment
    end
    A->>B: repay 100 WETH
```

### Who has a right to the ETH?

```mermaid
flowchart LR
    subgraph V["Price in the contract"]
        E1["5.70 ETH"] --> T1["2,269,323 tokens<br/>79% of them are unsold stock"]
        T1 --> P1["cheap: 0.0000025 ETH"]
    end
    subgraph F["Correct price"]
        E2["5.70 ETH"] --> T2["469,709 tokens<br/>that users hold"]
        T2 --> P2["0.0000121 ETH"]
    end

    style T1 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style T2 fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **100 ETH per purchase.** The contract requires `msg.value ≥ tokens × maxPrice`. With `maxPrice` = 10^13 wei this is
  about 18 ETH. 100 ETH is simply enough. The contract returns what it doesn't need: 93.2 ETH in the first round
  ([output.txt:56](output.txt)).
- **`maxPrice` = 10^13.** Above the real price of 3.76 × 10^12 wei. With the correct price this limit would be too low and
  the first purchase would fail.
- **7 rounds.** After them, one more round would bring less than 0.02 ETH.

---

## Remediation

1. **Count only tokens that users hold.** `token.totalSupply() - token.balanceOf(this)`.
2. **Or don't keep a stock.** Burn tokens that come back and create new ones for buyers. Then all existing tokens belong
   to users.
3. **Test the round trip.** A test that buys any amount and sells it at once must never end with a profit. Try it with 1%,
   50% and 100% of the stock.
4. **Don't allow buying and selling in one block.** This doesn't repair the price, but it makes such loops harder.

---

## Fix

**Price OMPX against the circulating supply, not the unsold inventory.** `getBuyBackPrice()`
divides the ETH reserve by `token.totalSupply() - token.balanceOf(this)` instead of
`token.totalSupply()`. That one line is the whole change: the `msg.value` handling, the
discount coefficients, the 9% fee, the storage layout and the external interface stay as they were.

```diff
         uint256 eth;
-        uint256 tokens = token.totalSupply();
+        uint256 tokens = token.totalSupply().sub(token.balanceOf(this)); // circulating supply: unsold inventory has no claim on the reserve
         if (buyBackValue > 0) {
             eth = address(this).balance.sub(buyBackValue);
         } else {
```

**Why it stops the exploit.** The vulnerable price counts the 1,799,614 OMPX that the contract
still holds as if they already owned a share of the reserve. A buyer of that inventory pays
`c · R · x / S` (`c` = discount coefficient, `R` = reserve, `x` = tokens bought, `S` = total supply)
and can sell straight back for `x / S` of the reserve, which now also holds 8/9 of the payment. A
round trip returns `1/c + (8/9)·(x/S)` of the price paid: with `c = 1.5` and `x/S = 0.793` that is
1.372, the 37% gain per round in the trace. Priced per circulating token (`C = S − inventory`),
bought inventory joins the circulating supply just like newly minted tokens, and a round trip
returns `C / (c·(C + x)) + (8/9)·x / (C + x)`, which is below 1 for any `c ≥ 1` and any `x`. At the
fork block the base price becomes ~1.2124e13 wei/OMPX (5.6955 ETH over 469,709 circulating OMPX), so
the purchase quote for the inventory is 18,186,634,454,733 wei/OMPX, above the attacker's
`maxPrice` of 1e13. The first `purchase()` reverts at `require(currentPrice <= maxPrice)`, the flash
loan unwinds and `OMPxContract` keeps its 5.6955 ETH. An attacker who accepts the new quote loses
5.1419 ETH on the first round trip (pays 32.7289 ETH for the inventory, gets 27.5870 ETH back).

**Provenance.** Derived. The DeFiHackLabs entry for this incident ("20240816 OMPx Contract -
FlashLoan") has its analysis marked "Pending", and no post-mortem, fix commit or redeploy of the 2018
contract was found. `purchase()` subtracts
`msg.value` while `buyBack()` does not; that subtraction is correct (it removes the buyer's own ETH,
already in `address(this).balance` during `purchase()`), so both quotes already use the pre-trade
reserve. What makes the round
trip pay is the divisor: tokens held by the contract dilute the price but are sold into a reserve that
the buyer then shares. Holders' buyback quote rises accordingly (the reserve is shared by 469,709
instead of 2,269,323 OMPX), which still pays out at most the ETH the contract holds.

**Verified with Foundry.** The patched source ([patch/src/OMPxContract.sol](patch/src/OMPxContract.sol))
is compiled with the on-chain contract's exact settings (solc 0.4.21, optimizer 200 runs; the
original source reproduces the deployed bytecode) and etched over `OMPxContract` at the fork block
([patch/runtime/](patch/runtime/0x09a80172ed7335660327cd664876b5df6fe06108.hex)).
[test/OMPxContract_patch.sol](test/OMPxContract_patch.sol) runs the PoC's `AttackerC` against both
versions (deployed with CREATE2: the fork state already has code at its CREATE address):

```bash
_shared/run_poc.sh 2024-08-OMPxContract_exp --match-path test/OMPxContract_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_roundTripDrainsReserve` (control, original code) | PASS: attacker gains 4.372869914943298279 ETH, `OMPxContract` loses the same |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts (purchase quote 1.8187e13 > `maxPrice` 1e13); attacker 0 ETH, `OMPxContract` keeps 5.695502502278028347 ETH |
| `test_patched_roundTripLosesAtAnyAcceptedPrice` (attacker accepts the new quote) | PASS: 4 whole-inventory round trips with 100 ETH, each one a loss (round 1: −5.1419 ETH); 69.7447 ETH left, the reserve gains 30.2553 ETH |
| `test_patched_purchaseAndBuyBackStillWork` (functionality) | PASS: a user buys 100,000 OMPX for exactly the quote (1.8187 ETH, rest refunded) and sells them back for 1.2834 ETH; the reserve covers every circulating token |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" jumps to the new divisor in
`getBuyBackPrice()`; the walkthrough follows the first `purchase()` until it reverts.

---

## How to reproduce

```bash
_shared/run_poc.sh 2024-08-OMPxContract_exp -vvvvv
```

- RPC: a **mainnet archive** endpoint is required (fork block 20,468,779). `foundry.toml` uses an
  Infura archive endpoint; the flash loan + replayed exchange calls need historical state at that
  block.
- Result: `[PASS] testExploit()`, attacker ETH balance `0 → 4.372869914943298279`.

Expected tail ([output.txt](output.txt)):

```
[PASS] testExploit() (gas: 1475935)
Logs:
  [Start] Attacker ETH balance before exploit: 0.000000000000000000
  [End] Attacker ETH balance after exploit: 4.372869914943298279

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Vulnerable sources fetched via Etherscan V2 into [sources/](sources/):
[OMPxContract.sol](sources/OMPxContract_09A801/OMPxContract.sol) and
[OMPxToken.sol](sources/OMPxToken_633B04/OMPxToken.sol). PoC: [test/OMPxContract_exp.sol](test/OMPxContract_exp.sol).*

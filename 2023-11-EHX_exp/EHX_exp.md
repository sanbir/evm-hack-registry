# EHX (Eterna) Exploit — Every Transfer Made the Token Buy Itself, So the Attacker Made 2,000 Transfers

> **Vulnerability classes:** vuln/logic/missing-check · vuln/defi/slippage · vuln/oracle/price-manipulation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.).
> Verbose trace: [output.txt](output.txt) (test `[PASS]`; the file captures the
> compiler-warning log and final balance lines — detailed per-call `-vvvvv`
> events were pruned by the runner, so reserve walk numbers below are derived
> from the PoC logic and on-chain sources rather than re-emitted `Sync` lines).
> Verified vulnerable source: [Token.sol](sources/Token_e1747a/Token.sol).

---

## Key info

| | |
|---|---|
| **Loss** | The token contract spent **2.001 BNB** of its own money. The attacker kept **1.909 WBNB**. The project published no total |
| **Vulnerable contract** | `Eterna` (EHX) token — [`0xe1747a23C44f445062078e3C528c9F4c28C50a51`](https://bscscan.com/address/0xe1747a23c44f445062078e3c528c9f4c28c50a51#code) |
| **Pool used** | EHX/WBNB PancakeSwap pair — `0x3407c5398256cc242a7a22c373D9F252BaB37458`. The victim is the token contract itself |
| **Attacker EOA** | [`0xddaaedcf226729def824cc5c14382c5980844d1f`](https://bscscan.com/address/0xddaaedcf226729def824cc5c14382c5980844d1f) |
| **Attacker contract** | [`0x9d0d28f7b9a9e6d55abb9e41a87df133f316c68c`](https://bscscan.com/address/0x9d0d28f7b9a9e6d55abb9e41a87df133f316c68c) |
| **Attack tx** | [`0x8b528372b743b4b8c4eb0904c96529482653187c19e13afaa22f3ba4e08fbfbb`](https://app.blocksec.com/explorer/tx/bsc/0x8b528372b743b4b8c4eb0904c96529482653187c19e13afaa22f3ba4e08fbfbb) |
| **Chain / block / date** | BSC / 33,503,911 / Nov 14, 2023 |
| **Compiler** | Solidity v0.8.0 (token), v0.6.9 (DODO pool); PoC compiled with **Solc 0.8.34** |
| **Bug class** | A purchase with the contract's money that anyone can start, as often as they like and at any price |

---

## TL;DR

The EHX token has a feature called *buyback*: the contract uses its own BNB to buy EHX in the pool, and the price goes up. This
should help the holders. **But every normal transfer starts a buyback, and there is no limit.** So the attacker first bought
EHX, then made 2,000 tiny transfers. Each of them made the contract buy more EHX for 0.001 BNB. Then the attacker sold their EHX to
a pool that was now full of the contract's money.

1. The attacker borrows 5.589 WBNB with a flash loan and buys EHX.
2. They send a tiny amount of EHX to the pair and take it back with `skim()`. They do this 2,000 times.
3. Each transfer starts a buyback of 0.001 BNB. The contract spends 2.001 BNB in all, for a pool that held only 0.118 WBNB
   before the attack.
4. They sell their EHX and get 7.498 WBNB.
5. They repay the loan. **1.909 WBNB** remain ([output.txt:1570](output.txt)).

> The saved trace of this attack contains only the balances before and after it. All other numbers on this page come from our
> tests of the original and of the repaired contract. See the Fix section.

---

## Background — what EHX does

Eterna (EHX) takes a fee of 25% from each transfer. The contract collects these tokens, sells them for BNB and uses the BNB
for marketing, for the developers and for buybacks. At the time of the attack, the contract held
5.288 BNB.

A **buyback** is a purchase with the contract's own money. The bought tokens go to a dead address, so nobody can sell them
again. The WBNB goes into the pool, and all other EHX become a little more valuable.

---

## The vulnerable code

```solidity
if(canBuyBack && address(this).balance > buyBackAmount * 10 && !automatedMarketMakerPairs[from] && !swapping){
        buyBackTokens(buyBackAmount);          // ⚠️ on every transfer, without a limit
}
```
([Token.sol:1127-1129](sources/Token_e1747a/Token.sol#L1127-L1129))

```solidity
uniswapV2Router.swapExactETHForTokensSupportingFeeOnTransferTokens{value: amount}(
    0, // accept any amount of Tokens          // ⚠️ and at any price
```
([Token.sol:1195-1196](sources/Token_e1747a/Token.sol#L1195-L1196))

`buyBackAmount` is 0.001 BNB. The only conditions are that the contract has more than 0.01 BNB and that the sender isn't the pair.

---

## Root cause — why it was possible

**A stranger decides when the contract spends its money, and how often.** One buyback of 0.001 BNB is harmless. 2,001 buybacks in one
transaction are like one purchase for 2 BNB at a moment that the attacker chooses. The attacker buys before it and sells
after it. This is called a **sandwich**.

| WBNB | Without the buybacks | With 2,001 buybacks |
|---|---:|---:|
| Attacker pays for EHX | 5.589 | 5.589 |
| Contract pays for EHX | 0.001 | **2.001** |
| Attacker gets for their EHX | 5.501 | **7.498** |
| Result for the attacker | −0.089 | **+1.909** |

### What is not the cause

- **`skim()`.** An older version of this page said that `skim()` and the fee of 25% made the pair's reserves wrong. They
  don't. `skim()` only gives the attacker most of the tiny transfer back, so that 2,000 transfers cost almost nothing.
  Any other cheap transfer would work too.
- **The transfer fee.** If the pair paid no fee, the attack would still work. The sender starts the buyback, not the fee.
- **The flash loan.** It only gives the money for the first purchase.

---

## Preconditions

- Buybacks are switched on, and the contract holds more than 0.01 BNB.
- The pool is small, so that 2 BNB change the price a lot.
- The attacker owns a large part of the freely traded EHX at this moment. They buy it at the start.
- About 170 million gas for 2,000 rounds. This was possible in one BSC transaction.

---

## Attack walkthrough (ground-truth table)

| # | Step | WBNB of the attacker | BNB of the token contract |
|---|---|---:|---:|
| 1 | Flash loan of 5.589328 WBNB from DODO | +5.589 | — |
| 2 | Buy EHX with all of it | −5.589 | — |
| 3 | Choose the tiny amount: EHX balance / 300,000,000 ([EHX_exp.sol:56](test/EHX_exp.sol#L56)) | — | — |
| 4 | **2,000 × `EHX.transfer(pair)` and `pair.skim(attacker)`** | — | **−2.000** |
| 5 | Sell all EHX. This transfer starts one more buyback | +7.498 | −0.001 |
| 6 | Repay DODO | −5.589 | — |
| | **Result** | **+1.909** | **−2.001** |

### Profit accounting (WBNB)

| Direction | Amount (WBNB) |
|---|---:|
| Borrowed from DODO | +5.589328092301986679 |
| Spent on EHX | −5.589328092301986679 |
| Received for EHX | +7.498417208032972795 |
| Repaid to DODO | −5.589328092301986679 |
| **Net profit** | **+1.909089115730585116** |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant T as EHX token contract
    participant P as EHX/WBNB pair

    A->>P: buy EHX for 5.589 WBNB
    loop 2,000 times
        A->>T: transfer a tiny amount to the pair
        rect rgb(255,235,238)
        T->>P: buyback: 0.001 BNB of the contract
        P-->>T: EHX, sent to a dead address
        end
        A->>P: skim(), get the tiny amount back
    end
    Note over P: 2 BNB richer, EHX is more expensive
    A->>P: sell EHX
    P-->>A: 7.498 WBNB
```

### Why it pays

```mermaid
flowchart LR
    A["1. Attacker buys EHX<br/>at a low price"] --> B["2. The contract must buy<br/>2,001 times"]
    B --> C["3. Attacker sells EHX<br/>at a high price"]
    B -. "at most one buyback<br/>in each block" .-> D["The price stays low,<br/>the attacker loses money"]

    style A fill:#fff3e0,stroke:#ef6c00
    style B fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style C fill:#ffcdd2,stroke:#c62828
    style D fill:#c8e6c9,stroke:#2e7d32
```

---

## Why each magic number

- **5.589 WBNB**: this buys most of the EHX in a small pool. The more EHX the attacker owns, the more of the contract's BNB they
  get.
- **2,000 rounds**: more rounds bring more profit, but they also need more gas.
- **Balance / 300,000,000**: the attacker loses 25% of each tiny transfer. With such a small amount this doesn't matter.

---

## Remediation

1. **Limit how often a buyback can happen**, for example once in each block. See the Fix section.
2. **Don't spend the contract's money inside `transfer()`.** Let a trusted account or a time plan start it.
3. **Set a minimum result for each purchase**, from a price that can't be changed in the same transaction. The current reserves
   of the pool aren't good for this, because the attacker can change them first.
4. **Limit the total for each day.** Then a mistake costs little.

---

## Fix

**Let a transfer trigger the token's automatic buyback at most once per block.** `_transfer()`
records the block of the last automatic buyback in a new `lastBuyBackBlock` variable and skips
the buyback when one already ran in the current block. The variable is appended after the last
state variable; there is no constructor, immutable or interface change, and the transfer fee,
`swapAndLiquify` and the buyback amount are unchanged.

```diff
     mapping (address => bool) private _isExcludedFromFeesAndSwapLiquify;
+
+    // block of the last automatic buyback: at most one buyback per block
+    uint256 private lastBuyBackBlock;
 
 ...
-        if(canBuyBack && address(this).balance > buyBackAmount * 10 && !automatedMarketMakerPairs[from] && !swapping){
+        if(canBuyBack && address(this).balance > buyBackAmount * 10 && !automatedMarketMakerPairs[from] && !swapping && block.number > lastBuyBackBlock){
+                lastBuyBackBlock = block.number;
                 buyBackTokens(buyBackAmount);
         }
```

**Why it stops the exploit.** The profit does not come from the pair's `skim`: it comes from the
token contract's own BNB. On the original code every EHX transfer from a non-pair address, while
the contract holds more than 0.01 BNB, makes the contract spend `buyBackAmount` (0.001 BNB) buying
EHX for `0xdead`, with `amountOutMin` 0. The donate-and-skim loop is just a cheap way to make 2,000
such transfers (each slice is `balance / 300e6` and `skim` returns most of it). In the vulnerable
run the contract spends **2.001 BNB** on 2,001 buybacks (2,000 loop transfers plus the final sell)
into a pool that held only 0.118 WBNB at the fork block, and the attacker sells into that pump for
7.498 WBNB. With the fix only the first loop transfer buys back; the other 2,000 transfers in the
block skip it. The sell then returns 5.5006 WBNB, short of the 5.5893 WBNB flash loan, so the repay
`WBNB.transfer` reverts and the whole attack unwinds; the token contract keeps its 5.288 BNB.

**Provenance.** No post-mortem from Eterna and no fixed redeploy were found. MetaSec's alert
(https://x.com/MetaSec_xyz/status/1724691996638618086) and the
[DeFiHackLabs entry](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/past/2023/README.md#20231115-ehx---lack-of-slippage-control)
("Lack of Slippage Control") only name the incident, so this fix is derived. A slippage bound on the
buyback computed from the pool's own reserves would not help (the attacker sets those reserves);
what makes the attack pay is that anyone can repeat the buyback as often as they like in one
transaction, so the fix removes the repeatability. The measured profit (1.909 WBNB) is the
2.001 BNB of buybacks less swap costs.

**Verified with Foundry.** The patched source ([patch/src/Token.sol](patch/src/Token.sol)) is
compiled with the on-chain contract's exact compiler settings (solc 0.8.7), immutables carried
over, and etched over the live token at the fork block
([patch/runtime/](patch/runtime/0xe1747a23c44f445062078e3c528c9f4c28c50a51.hex)).
[test/EHX_patch.sol](test/EHX_patch.sol) deploys the exploit contract of
[test/2023-11-EHX.sol](test/2023-11-EHX.sol) unchanged and runs it against both versions. The
attack needs about 170M gas, more than the forked BSC block's gas limit, so the block gas limit is
disabled (without the flag the original `testExploit()` fails with `OutOfGas` as well):

```bash
_shared/run_poc.sh 2023-11-EHX_exp --disable-block-gas-limit -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_buybackLoopDrainsTokenBnb` (control, original code) | PASS: exploit ends with 1.909089115730585116 WBNB; the EHX contract spends 2.001 BNB on buybacks |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts on the flash-loan repay; exploit holds 0 WBNB, the EHX contract keeps 5.288328092301986679 BNB, pair WBNB unchanged |
| `test_patched_loopTriggersOneBuyback` (the loop alone, 50 iterations) | PASS: the contract spends exactly 0.001 BNB (one buyback) |
| `test_patched_buybackStillRunsOncePerBlock` (honest transfers) | PASS: the recipient gets 75% (25% fee unchanged); the first transfer buys back, a second in the same block does not, the next block's does |

The PoC's own `testExploit()` (both test files) still passes: 1.909089115730585116 WBNB.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" jumps to the second loop transfer, where the
buyback check now fails and the contract spends no BNB.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella
DeFiHackLabs repo does not whole-compile):

```bash
_shared/run_poc.sh 2023-11-EHX_exp --mt testExploit -vvvvv
```

- RPC: a **BSC archive** endpoint is required — the fork block 33,503,911 is
  historical. `foundry.toml` uses `https://bsc-mainnet.public.blastapi.io`;
  pruned public RPCs will fail with `header not found` / `missing trie node`.
- The DODO `DPPOracle` (`0xFeAFe253802b77456B4627F8c2306a9CeBb5d681`) flash-loan
  callback is `DPPFlashLoanCall`, matched by the PoC
  ([EHX_exp.sol:53](test/EHX_exp.sol#L53)).

Expected tail ([output.txt](output.txt)):

```
Ran 1 test for test/EHX_exp.sol:EHXExploit
[PASS] testExploit() (gas: 169795096)
Logs:
  Exploiter WBNB balance before attack: 0.000000000000000000
  Exploiter WBNB balance after attack: 1.909089115730585116
```

> **Trace caveat:** [output.txt](output.txt) as produced by the runner contains
> the compiler-warning block and the final two log lines only; the detailed
> per-call `-vvvvv` events (individual `Sync` / `Transfer` / `Swap`) were not
> retained. The attack mechanics and all figures above are reconstructed from
> the PoC source and the verified on-chain token/pair sources.

---

*Reference: [MetaSec analysis](https://x.com/MetaSec_xyz/status/1724691996638618086); attacker EOA `0xddaaedcf…4d1f`, attack tx `0x8b528372…08fbfbb` on BSC.*

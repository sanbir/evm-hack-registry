# Starlink Exploit — Changed Fee Shares and an Old Saved Total Make Each Transfer Cost Almost Twice Its Amount

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/defi/pair-reserve-desync · vuln/logic/missing-state-update

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.). Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources: [StarlinkCoin.sol](sources/StarlinkCoin_518281/StarlinkCoin.sol)
> (the token with the bug) and [PancakePair.sol](sources/PancakePair_425444/PancakePair.sol)
> (the victim pair).

---

## Key info

| | |
|---|---|
| **Loss** | **38.359839689566733894 WBNB** drained from the Starlink/WBNB PancakeSwap pair — the pool's entire WBNB reserve at the fork block ([output.txt:1050-1051](output.txt)) |
| **Vulnerable contract** | `StarlinkCoin` (reflective / fee-on-transfer ERC20) — [`0x518281F34dbf5B76e6cdd3908a6972E8EC49e345`](https://bscscan.com/address/0x518281F34dbf5B76e6cdd3908a6972E8EC49e345#code) |
| **Victim pool** | Starlink/WBNB PancakeSwap pair — [`0x425444dA1410940CFdfB6A980Bd16aA7a5376d6D`](https://bscscan.com/address/0x425444dA1410940CFdfB6A980Bd16aA7a5376d6D) |
| **Flash sources** | 3 DODO V2 pools — `0x0fe261aeE0d1C4DFdDee4102E82Dd425999065F4`, `0x6098A5638d8D7e9Ed2f952d35B2b67c34EC6B476`, `0xFeAFe253802b77456B4627F8c2306a9CeBb5d681` |
| **Attacker EOA** | not used directly — the test contract `0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496` (the live attacker contract) drives the whole attack |
| **Attacker contract** | `0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496` |
| **Attack tx** | [`0x146586f05a4513136deab3557ad15df8f77ffbcdbd0dd0724bc66dbeab98a962`](https://bscscan.com/tx/0x146586f05a4513136deab3557ad15df8f77ffbcdbd0dd0724bc66dbeab98a962) |
| **Chain / block / date** | BSC (chainId 56) / fork block **25,729,304** / Feb 17, 2023 |
| **Compiler / optimizer** | StarlinkCoin: Solidity **v0.8.2**, optimizer **disabled** (runs 200); PancakePair: **v0.5.16**, optimizer disabled (runs 200). Both non-proxy. |
| **Bug class** | Stale saved value: the owner changed the fee shares, but the saved sum of the shares stayed old, so a sender pays the fee ten times (or 12.5 times) |

---

## TL;DR

Starlink takes a fee of 10% when you sell and 8% when you buy. This fee is split into three shares. The contract calculated the
sum of the shares once and saved it: 7 + 2 + 1 = 10. Later the owner changed the shares to 0, 100 and 0. **The saved sum
stayed 10.** So the contract now divides by 10 instead of 100, and the marketing wallet gets ten times too much: the whole
amount instead of 10% of it. The sender pays twice. If the sender is the trading pool, the pool loses its tokens. The
attacker made the pool send tokens to them again and again until it had none left.

1. The attacker borrows 2,177.83 WBNB and buys Starlink. The pool sends 26.80 billion tokens to them **and 29.13
   billion to the marketing wallet** ([output.txt:66](output.txt)). Of 57.12 billion, only 1.19 billion stay in the pool
   ([output.txt:79](output.txt)).
2. They send the pool as many tokens as it has, call `skim()` and then `sync()`. After one round the pool has 0.20 billion
   ([output.txt:125](output.txt)). They repeat this 20 times. The pool has **613 raw units** ([output.txt:942](output.txt)).
3. Starlink is now extremely rare in this pool. They sell some and get **all 2,216.19 WBNB** ([output.txt:974-976](output.txt)).
4. They repay the loans and keep **38.36 WBNB**, everything that the pool had before ([output.txt:1050-1051](output.txt)).

---

## Background — what Starlink does

`StarlinkCoin` is a token with 9 decimals and a fee on trades in its PancakeSwap pool:

| | Fee | Shares at the start (liquidity / marketing / burn) | Shares at the attack |
|---|---|---|---|
| Sell (tokens go to the pool) | 10% | 7 / 2 / 1 | **0 / 100 / 0** |
| Buy (tokens leave the pool) | 8% | 5 / 2 / 1 | **0 / 100 / 0** |

The owner can change the shares with `SetSellValues()` and `SetBuyValues()`.

**`skim()` and `sync()`** are public functions of every PancakeSwap pair. `skim()` sends away all tokens that the pair has
beyond its saved reserves. `sync()` changes the reserves to the current balance.

The pool before the attack ([output.txt:59](output.txt)): 57,120,777,503.84 Starlink and 38.36 WBNB.

---

## The vulnerable code

### 1. The sum is calculated only once

```solidity
uint256 public sellFeeRate = LPSellFees.add(marketSellFees).add(burnSellFees);   // 10, at deployment
...
uint256 public buyFeeRate = LPBuyFees.add(marketBuyFees).add(burnBuyFees);       // 8, at deployment
```
([StarlinkCoin.sol:1026-1035](sources/StarlinkCoin_518281/StarlinkCoin.sol#L1026-L1035))

```solidity
function SetSellValues(uint lp,uint market, uint burn) external onlyOwner {
    LPSellFees = lp;
    marketSellFees = market;
    burnSellFees = burn;
    // ⚠️ sellFeeRate isn't calculated again
}
```
([StarlinkCoin.sol:1286-1290](sources/StarlinkCoin_518281/StarlinkCoin.sol#L1286-L1290))

### 2. The transfer uses new shares with the old sum

```solidity
uint256 _fee = amount.mul(buyFeeRate).div(100);                                       // 8% of the amount
...
super._transfer(sender,addressForMarketing, _fee.mul(marketBuyFees).div(buyFeeRate)); // ⚠️ _fee * 100 / 8
...
amount = amount.sub(_fee);
super._transfer(sender, recipient, amount);                                           // and 92% to the buyer
```
([StarlinkCoin.sol:1203-1212](sources/StarlinkCoin_518281/StarlinkCoin.sol#L1203-L1212))

`_fee × 100 / 8` is the whole amount. So the sender pays 100% to marketing and 92% to the buyer.

---

## Root cause — why it was possible

**One value was saved in two places, and only one of them was updated.** `sellFeeRate` and `buyFeeRate` should always be the
sum of the three shares. After `SetSellValues(0, 100, 0)` this was no longer true.

| Transfer of 100 tokens | Correct | Real |
|---|---:|---:|
| Buy: the receiver gets | 92 | 92 |
| Buy: marketing gets | 8 | **100** |
| **Buy: the pool pays** | **100** | **192** |
| **Sell: the seller pays** | **100** | **190** |

The trace shows it directly. The pool sends 26,801,068,804.80 tokens to the attacker and 29,131,596,526.96 to the marketing
wallet ([output.txt:66-68](output.txt)). The second number is the full size of the trade.

**`skim()` makes this a weapon.** `skim()` should only give away extra tokens. Here, each token that it gives away costs the
pool almost one more from its reserve. In each round the pool loses about 83% of its tokens.

### What is not the cause

- **The transfer fee as such.** An older version of this page said that a normal fee token can be emptied with `skim()`. This
  is wrong. If the fee comes out of the amount, `skim()` costs the pool exactly the extra tokens and nothing more.
- **PancakeSwap.** The pair works as designed. It can't know that a transfer costs more than its amount.
- **The first purchase.** The attacker asked for 51% of the pool's tokens, which is less than a fair amount for 2,177 WBNB.
- **The flash loans.** They only pay for the first purchase.

---

## Preconditions

- The owner has changed the shares so that their sum is larger than 10 (sell) or 8 (buy). This was the state of the token at
  the fork block.
- The pair and the attacker aren't on the list of accounts without a fee.
- About 2,178 WBNB for some seconds. Three DODO pools lent them without a fee.

---

## Attack walkthrough (with on-chain numbers from the trace)

Starlink has 9 decimals.

| # | Step | Starlink in the pool | WBNB in the pool | Trace |
|---|---|---:|---:|---|
| 0 | Start | 57,120,777,503.84 | 38.36 | [output.txt:59](output.txt) |
| 1 | Borrow 877.38 + 517.36 + 783.09 WBNB from three DODO pools | — | — | [output.txt:17](output.txt), [output.txt:27](output.txt), [output.txt:38](output.txt) |
| 2 | Buy 51% of the pool's Starlink; the pool pays 1.92 times this amount | 1,188,112,172.08 | 2,216.19 | [output.txt:79](output.txt) |
| 3 | **Round 1: send, `skim()`, `sync()`** | 204,355,293.60 | 2,216.19 | [output.txt:125](output.txt) |
| 4 | Round 2 | 35,149,110.50 | 2,216.19 | [output.txt:168](output.txt) |
| 5 | Round 3 | 6,045,647.01 | 2,216.19 | [output.txt:211](output.txt) |
| 6 | Rounds 4 to 20 | 0.000000613 | 2,216.19 | [output.txt:942](output.txt) |
| 7 | Sell half of the remaining Starlink | — | about 0 | [output.txt:974-976](output.txt) |
| 8 | Repay the three loans | — | — | [output.txt:993-1030](output.txt) |

Round 1 in detail: the attacker sends 1,188,112,172 tokens, and 1,069,300,955 arrive. `skim()` sends these to the attacker
(983,756,878 after the fee) and **1,069,300,955 to marketing** ([output.txt:105-107](output.txt)). So the pool pays
2,053,057,833 but received only 1,069,300,955.

### Profit / loss accounting (WBNB)

| | WBNB |
|---|---:|
| Borrowed and spent | −2,177.831607672464852249 |
| Received from the last sale | +2,216.191447362031586143 |
| **Profit** | **+38.359839689566733894** |
| WBNB in the pool before the attack | 38.359839689566853695 |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant P as Starlink/WBNB pool
    participant M as Marketing wallet

    A->>P: buy Starlink for 2,177.83 WBNB
    P-->>A: 26.80 billion tokens
    P-->>M: 29.13 billion tokens
    loop 20 rounds
        A->>P: send as many tokens as the pool has
        rect rgb(255,235,238)
        A->>P: skim()
        P-->>A: 92% of the extra tokens
        P-->>M: 100% of the extra tokens
        end
        A->>P: sync(): accept the lower balance
    end
    A->>P: sell Starlink
    P-->>A: 2,216.19 WBNB
```

### The calculation of the fee

```mermaid
flowchart TD
    O["Owner sets the shares<br/>to 0 / 100 / 0"] --> S["The saved sum stays 8"]
    S --> F["Marketing share = fee x 100 / 8<br/>= the whole amount"]
    F --> P["The pool pays 192<br/>to send 100"]
    P --> K["Each skim() takes tokens<br/>out of the reserve"]

    style O fill:#e3f2fd,stroke:#1565c0
    style S fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style F fill:#fff3e0,stroke:#ef6c00
    style K fill:#ffcdd2,stroke:#c62828
```

---

## Why each magic number

- **51% of the pool's Starlink** ([test/Starlink_exp.sol:66](test/Starlink_exp.sol#L66)): the pool pays 1.92 times this amount, so
  98% of its tokens leave. 53% would be more than it has, and the trade would fail.
- **`> 1000`** ([test/Starlink_exp.sol:49](test/Starlink_exp.sol#L49)): the loop stops when the pool has fewer than 1,000 raw units.
- **20 rounds**: each round leaves 17.2% of the tokens. `1.188e18 × 0.172^20` is about 613.
- **Half of the tokens in the last sale** ([test/Starlink_exp.sol:76](test/Starlink_exp.sol#L76)): a sale costs the seller 190%, so
  the attacker can't sell everything at once.

---

## Remediation

1. **Calculate the sum when you need it**, or update it in every function that changes a share. The Fix section uses the first
   way.
2. **Check the result of a fee calculation.** All parts together must equal the amount. One `require` is enough.
3. **Limit the owner's settings.** `SetSellValues()` should refuse shares whose sum isn't 10.
4. **Test with changed settings.** A test with the start values never shows this mistake.
5. **Test the token with a real pair**: send, `skim()`, `sync()`. The reserve must be the same as before.

---

## Fix

**Split the transfer fee by its own parts so the payer is never charged more than the amount.**
`_transfer()` divides each fee share by the live sum of the three shares instead of the cached
`sellFeeRate` / `buyFeeRate`. Six expressions change and nothing else: no storage layout change,
no interface change, no line shift. The declared 10% sell / 8% buy rates stay as they are; the
values set by `SetSellValues()` / `SetBuyValues()` become weights of that fee.

```diff
                 uint256 _fee = amount.mul(sellFeeRate).div(100);
-                super._transfer(sender,mintContract, _fee.mul(LPSellFees).div(sellFeeRate));
-                super._transfer(sender, addressForMarketing, _fee.mul(marketSellFees).div(sellFeeRate));
-                super._transfer(sender, BurnAddr, _fee.mul(burnSellFees).div(sellFeeRate));
+                super._transfer(sender,mintContract, _fee.mul(LPSellFees).div(LPSellFees.add(marketSellFees).add(burnSellFees)));
+                super._transfer(sender, addressForMarketing, _fee.mul(marketSellFees).div(LPSellFees.add(marketSellFees).add(burnSellFees)));
+                super._transfer(sender, BurnAddr, _fee.mul(burnSellFees).div(LPSellFees.add(marketSellFees).add(burnSellFees)));
                 amount = amount.sub(_fee);
 ...
                 uint256 _fee = amount.mul(buyFeeRate).div(100);
-                super._transfer(sender,mintContract, _fee.mul(LPBuyFees).div(buyFeeRate));
-                super._transfer(sender,addressForMarketing, _fee.mul(marketBuyFees).div(buyFeeRate));
-                super._transfer(sender, BurnAddr, _fee.mul(burnBuyFees).div(buyFeeRate));
+                super._transfer(sender,mintContract, _fee.mul(LPBuyFees).div(LPBuyFees.add(marketBuyFees).add(burnBuyFees)));
+                super._transfer(sender,addressForMarketing, _fee.mul(marketBuyFees).div(LPBuyFees.add(marketBuyFees).add(burnBuyFees)));
+                super._transfer(sender, BurnAddr, _fee.mul(burnBuyFees).div(LPBuyFees.add(marketBuyFees).add(burnBuyFees)));
                 amount = amount.sub(_fee);
```

**Why it stops the exploit.** `sellFeeRate` and `buyFeeRate` are computed once, at deployment,
from the 7/2/1 and 5/2/1 defaults. `SetSellValues()` and `SetBuyValues()` change the shares but
never recompute the rates. At the fork block the shares are 0/100/0 on both sides while the cached
rates are still 10 and 8 (read on the fork by the patch test), so the marketing share is
`_fee * 100 / 10` = the whole amount, paid **on top of** the 90% (sell) or 92% (buy) that is
delivered. A transfer out of the pair therefore costs the pair about 1.92x what it sends: every
`skim()` payout of the excess takes almost as much again out of the reserve, and `sync()` records
the loss. That is what grinds the Starlink reserve from 1.19e18 to 613 wei. With the fix the three
shares always add up to `_fee`, so the pair pays exactly what it sends. In the seed swap the pair
keeps 27.99e18 Starlink (not 1.19e18); the attacker holds 26.80e18 and the first transfer of the
drain loop, which must send the pair's whole balance, reverts with
`ERC20: transfer amount exceeds balance`. The flash loans unwind and the pair keeps its 38.36 WBNB.
Even with enough Starlink in hand, a transfer / `skim` / `sync` round now leaves the reserve
unchanged.

**Provenance.** Derived. No post-mortem with a code-level cause, fix commit or patched redeploy
was found: DeFiHackLabs lists the incident only as a business-logic flaw (~$12k) and links two X
posts that cannot be read without login. The cause above was read from the verified source and the
attack trace (each taxed transfer sends ~100% of the amount to the marketing wallet, e.g.
1,188,112,172,079,822,970 of a 1,188,112,172,079,822,979 transfer, [output.txt](output.txt)). The
fee actually charged at the fork block is not a 7/2/1 split of a
10% fee, and an ordinary fee-on-transfer token, whose fee comes out of the amount, cannot be drained
by `skim()` / `sync()`, because each `skim()` then costs the pair exactly the excess it pays out.
Recomputing the rates inside the two setters would also restore the invariant, but only for future
calls; changing the divisor in `_transfer()` makes the token safe in the state it was actually in.
If the owner set all three weights of one side to 0, taxed transfers on that side would revert
(division by zero) instead of silently destroying the fee.

**Verified with Foundry.** The patched source ([patch/src/StarlinkCoin.sol](patch/src/StarlinkCoin.sol))
is compiled with the on-chain contract's exact compiler settings (v0.8.2, optimizer off), immutables
carried over, and etched over the live token at the fork block
([patch/runtime/](patch/runtime/0x518281f34dbf5b76e6cdd3908a6972e8ec49e345.hex)).
[test/Starlink_patch.sol](test/Starlink_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2023-02-Starlink_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: attacker ends with 38.359839689566733894 WBNB; pair WBNB 38.359839689566853695 → 0.000000000000119801; cached rates 10 / 8, share sums 100 / 100 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `ERC20: transfer amount exceeds balance`; attacker 0 WBNB; pair reserves unchanged (57,120,777,503,837,642,765 Starlink, 38.359839689566853695 WBNB) |
| `test_patched_skimSyncCannotShrinkReserve` | PASS: three transfer / `skim` / `sync` rounds of 10% of the reserve leave the Starlink reserve at 57,120,777,503,837,642,765 |
| `test_patched_routerSellAndBuyChargeDeclaredFee` (token still trades) | PASS: selling 1,000,000 Starlink debits the seller exactly 1,000,000 and sends the 10% fee to marketing (0.000602880534022765 WBNB out); buying back debits the pair exactly the swap output and the buyer receives 92% |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" jumps to the marketing share of the seed
swap's buy fee, which now takes 8% of the output instead of the whole output a second time.

---

## How to reproduce

The PoC runs offline against a locally-served anvil fork (no public RPC needed). `setUp` pins `createSelectFork("http://127.0.0.1:8546", 25_729_304)` ([test/Starlink_exp.sol:27-29](test/Starlink_exp.sol#L27-L29)); the shared harness replays the pinned BSC state from `anvil_state.json`.

```bash
_shared/run_poc.sh 2023-02-Starlink_exp --mt testExploit -vvvvv
```

- EVM: `evm_version = "cancun"` ([foundry.toml:6](foundry.toml#L6)). The fork is served from the local anvil port 8546; do **not** point this at a public RPC unless you also regenerate `anvil_state.json` at block 25,729,304.
- Result: `[PASS] testExploit()` with `Attacker WBNB balance after exploit: 38.359839689566733894`.

Expected tail ([output.txt:4-7](output.txt) and [output.txt:1050-1056](output.txt)):

```
Ran 1 test for test/Starlink_exp.sol:ContractTest
[PASS] testExploit() (gas: 1659496)
Logs:
  Attacker WBNB balance after exploit: 38.359839689566733894

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 16.58s (15.45s CPU time)
```

---

*Reference: NumenAlert — https://twitter.com/NumenAlert/status/1626447469361102850 ; bbbb — https://twitter.com/bbbb/status/1626392605264351235 (Starlink / Starlink Coin, BSC, Feb 2023).*

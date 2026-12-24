# Compounder Finance Exploit — A Public Function Added Liquidity at Any Price, and the Attacker Set a Bad One

> **Vulnerability classes:** vuln/defi/slippage · vuln/oracle/price-manipulation · vuln/access-control/missing-auth

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated
> PoCs that do not compile together, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable sources:
> [StrategyDAICurve.sol](sources/StrategyDAICurve_af274e/StrategyDAICurve.sol) (the bug); also involved:
> [cVault_DAI.sol](sources/cVault_DAI_238174/cVault_DAI.sol),
> [yDAI.sol](sources/yDAI_16de59/yDAI.sol),
> [Curve y-pool (Vyper)](sources/Vyper_contract_45F783/Vyper_contract.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **27,136.84 DAI** in this transaction. The header of the original PoC says `~27,174K USD`. The vault held only 32,637 DAI, so this most likely means $27,174 |
| **Vulnerable contract** | `StrategyDAICurve`, function `deposit()` — [`0xaf274e912243b19B882f02d731dacd7CD13072D0`](https://etherscan.io/address/0xaf274e912243b19b882f02d731dacd7cd13072d0#code) |
| **Vault with the users' money** | `cVault_DAI` — [`0x2381742592ab54dC2e89f193AF682D914A8b24C1`](https://etherscan.io/address/0x2381742592ab54dC2e89f193AF682D914A8b24C1#code) |
| **Pool that the attacker unbalanced** | Curve's **Y pool** — `0x45F783CCE6B7FF23B2ab2D70e416cdb7D6055f51` |
| **Attacker EOA** | [`0x0e816b0d0a66252c72af822d3e0773a2676f3278`](https://etherscan.io/address/0x0e816b0d0a66252c72af822d3e0773a2676f3278) |
| **Attacker contract** | [`0x2d7973177d594237a9b347cd41082af4cbb40f2b`](https://etherscan.io/address/0x2d7973177d594237a9b347cd41082af4cbb40f2b) |
| **Attack tx** | [`0xcff84cc137c92e427f720ca1f2b36fbad793f34ec5117eed127060686e6797b1`](https://etherscan.io/tx/0xcff84cc137c92e427f720ca1f2b36fbad793f34ec5117eed127060686e6797b1) |
| **Chain / block / date** | Ethereum mainnet / fork at **17,426,064** / June 2023 |
| **Compiler** | cVault/Strategy: Solidity v0.6.12 (optimizer, 50000 runs); yDAI: v0.5.12; Curve: vyper 0.1.0b16 |
| **Bug class** | No minimum result (slippage limit): `add_liquidity(..., 0)` in a function that anyone can call |
| **Flash-loan source** | Uniswap V3 DAI/USDC pool (`0x5777…2168`), 1,239,990 DAI |

---

## TL;DR

Compounder's vault collects DAI from users. Its *strategy* puts this DAI into a Curve pool. When you add coins to a pool,
you should always say: "I want at least this many pool tokens." The strategy said: "**At least 0.**" And anyone could start this
step with the public function `deposit()`. So the attacker first made the pool's prices terrible, then told the strategy
to add the users' DAI, and then took the difference.

1. The attacker borrows 1,239,990 DAI and buys 86% of the vault's shares for 200,000 DAI, at a fair price
   ([output.txt:85-204](output.txt)).
2. They change 1,000,000 DAI into yDAI and swap everything in the Curve pool. Now the pool is full of yDAI, and yDAI is cheap
   there ([output.txt:358-560](output.txt)).
3. They withdraw from the vault. This moves the other users' DAI into the strategy ([output.txt:713-726](output.txt)).
4. They call the strategy's `deposit()`. It gives **33,735 yDAI** to the pool and gets only **361,386 pool tokens, about 11%** of the
   fair number ([output.txt:793-897](output.txt)).
5. They swap back. The strategy's lost value is now part of what they receive. After they repay the loan, **27,136.84 DAI**
   remain.

---

## Background — the contracts and how they price shares

- **`cVault_DAI`** takes DAI and gives shares (cDAI). Its value is its own DAI plus everything in the strategy
  ([cVault_DAI.sol:804-807](sources/cVault_DAI_238174/cVault_DAI.sol#L804-L807)).
- **`StrategyDAICurve`** changes DAI into yDAI and adds the yDAI to Curve's Y pool. It gets pool tokens (yCRV).
- **Curve's Y pool** holds four tokens of about one dollar each: yDAI, yUSDC, yUSDT and yTUSD. If you add only one of them, and
  the pool already has too much of it, you get few pool tokens. This is normal and protects the pool.

| Before the attack | |
|---|---:|
| DAI in the vault | 32,636.92 |
| Vault shares | 219,108.44 |
| DAI in the strategy | 0 |

In June 2023 nobody took care of this project any more. Its developers had disappeared in 2020 after a theft of their own.

---

## The vulnerable code

```solidity
function deposit() public {                                    // ⚠️ anyone can call it
    uint _want = IERC20(want).balanceOf(address(this));
    if (_want > 0) {
        ...
        yERC20(y).deposit(_want);                              // DAI becomes yDAI
    }
    uint _y = IERC20(y).balanceOf(address(this));
    if (_y > 0) {
        ...
        ICurveFi(curve).add_liquidity([_y,0,0,0],0);           // ⚠️ accepts any result, even 0
    }
```
([StrategyDAICurve.sol:193-205](sources/StrategyDAICurve_af274e/StrategyDAICurve.sol#L193-L205))

The last `0` is the minimum number of pool tokens.

---

## Root cause — why it was possible

**The strategy traded without a price limit, at a moment chosen by the attacker.**

| The strategy's deposit | Fair | Real |
|---|---:|---:|
| yDAI given | 33,735.02 | 33,735.02 |
| Pool tokens (yCRV) received | about 3,350,000 | **361,385.57** |
| Part of the value | 100% | **about 11%** |

The missing 89% didn't disappear. They stayed in the pool, and the attacker was the next person to trade. This is a
**sandwich**: first make the price bad, then let the victim trade, then trade back.

A limit on who may call `deposit()` alone wouldn't be enough. The functions `earn()` of the vault and of the controller are
also public, and they lead to the same line.

### What is not the cause

- **`get_virtual_price()`.** An older version of this page blamed this price function. It moved from 0.011368 to 0.011405,
  which is 0.3%. And when the attacker withdrew from the vault, the strategy had no pool tokens at all, so the number wasn't
  even used.
- **The withdrawal of 234,379 DAI for a deposit of 200,000 DAI.** This looks like a profit, but it isn't. Before it, the attacker
  had sent 39,990 DAI to the strategy. The vault counted this gift, and the attacker got 86% of it back. Together they
  **lost** 5,610 DAI in this step.
- **The price of a vault share.** The attacker bought at the fair price.
- **The flash loan.** It only gives the money to move the pool.

---

## Preconditions

- `deposit()` or `earn()` is public.
- The minimum result is 0.
- The strategy has DAI. The attacker arranged this: they withdrew so much from the vault that all remaining DAI was in the
  strategy.
- About 1.24 million DAI for one transaction, from a Uniswap V3 flash loan.

---

## Step-by-step attack walkthrough (numbers from the trace)

| # | Step | Numbers | Trace |
|---|---|---|---|
| 1 | Flash loan from Uniswap V3 | +1,239,990 DAI; the fee is 124 DAI | [output.txt:48-54](output.txt) |
| 2 | Deposit into the vault | −200,000 DAI, +1,342,703 cDAI (86% of all shares) | [output.txt:204](output.txt) |
| 3 | Deposit into yDAI | −1,000,000 DAI, +882,026.62 yDAI | [output.txt:256](output.txt) |
| 4 | **Swap all yDAI in the Y pool** | 50,000 for yUSDC, 160,000 for yTUSD, 672,026.62 for yUSDT | [output.txt:358](output.txt), [output.txt:458](output.txt), [output.txt:560](output.txt) |
| 5 | Send the last DAI to the strategy | −39,990 DAI | [output.txt:567](output.txt) |
| 6 | Withdraw all shares from the vault | +234,379.75 DAI; the vault is empty, 38,247.16 DAI stay in the strategy | [output.txt:575-703](output.txt) |
| 7 | **`StrategyDAICurve.deposit()`** | 38,247.16 DAI → 33,735.02 yDAI → 361,385.57 yCRV | [output.txt:726](output.txt), [output.txt:793](output.txt), [output.txt:897](output.txt) |
| 8 | Swap everything back to yDAI | +756,645.37, +51,086.45 and +103,287.97 yDAI | [output.txt:1044](output.txt), [output.txt:1146](output.txt), [output.txt:1248](output.txt) |
| 9 | Change yDAI into DAI | 911,019.80 yDAI → +1,032,871.09 DAI | [output.txt:1255-1279](output.txt) |
| 10 | Repay the flash loan | −1,240,114.00 DAI | [output.txt:1311](output.txt) |

The attacker put 882,026.62 yDAI into the pool and got 911,019.80 back. **The difference of 28,993.18 yDAI is what the strategy
lost.**

---

## Profit / loss accounting (DAI)

| | DAI |
|---|---:|
| yDAI: paid in and taken out | +32,871.09 |
| Vault: 234,379.75 out, 200,000 in | +34,379.75 |
| Gift to the strategy | −39,990.00 |
| Fee of the flash loan | −124.00 |
| **Profit** | **+27,136.84** |

The other users had 32,636.92 DAI before. The vault's value after the attack is 4,124.22 DAI.

---

## Diagrams

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant V as cVault_DAI
    participant S as Strategy
    participant C as Curve Y pool

    A->>V: deposit 200,000 DAI
    A->>C: swap 882,027 yDAI for other coins
    Note over C: too much yDAI, bad price for yDAI
    A->>S: send 39,990 DAI
    A->>V: withdraw all shares
    V-->>A: 234,380 DAI
    Note over S: holds 38,247 DAI, the other users' money
    A->>S: deposit()
    rect rgb(255,235,238)
    S->>C: add 33,735 yDAI, minimum = 0
    C-->>S: 361,386 yCRV, about 11% of the value
    end
    A->>C: swap back
    C-->>A: 911,020 yDAI, 28,993 more than before
```

```mermaid
flowchart LR
    B["1. Attacker makes<br/>yDAI cheap in the pool"] --> D["2. Strategy adds yDAI<br/>and accepts any result"]
    D --> E["3. Attacker swaps back<br/>and gets the difference"]
    D -. "with a minimum of 99%" .-> F["Curve refuses:<br/>Slippage screwed you"]

    style B fill:#fff3e0,stroke:#ef6c00
    style D fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style E fill:#ffcdd2,stroke:#c62828
    style F fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Always set a minimum result** when a contract adds liquidity or swaps. Calculate it from a price that the caller can't
   change in this moment. See the Fix section.
2. **Never write `0` as the minimum.** Search your code for it. It means "I accept any price".
3. **Limit who can start such trades**, or make sure that the price is checked for every way in: `deposit()` and both `earn()`
   functions.
4. **Trade a little at a time.** Many small deposits lose less than one large one, and an attack costs more than it brings.
5. **Take your money out of projects that nobody maintains.** This bug couldn't be fixed because nobody was there any more.

---

## Fix

**Give the strategy's Curve deposit a slippage floor.** `StrategyDAICurve.deposit()` used to add
its yDAI to the Curve y-pool with `min_mint_amount = 0`. It now asks Curve for at least 99% of the
LP tokens the yDAI is worth at the pool's virtual price
(`_y * yDAI.getPricePerFullShare() / get_virtual_price()`, the same price the strategy already uses
to value its LP in `balanceOfYYCRVinyTUSD()`). That one line is the whole patch: no storage
layout change, no constructor change, and `deposit()` stays public with the same signature.

```diff
         if (_y > 0) {
             IERC20(y).safeApprove(curve, 0);
             IERC20(y).safeApprove(curve, _y);
-            ICurveFi(curve).add_liquidity([_y,0,0,0],0);
+            ICurveFi(curve).add_liquidity([_y,0,0,0],_y.mul(yERC20(y).getPricePerFullShare()).div(ICurveFi(curve).get_virtual_price()).mul(99).div(100));
         }
```

**Why it stops the exploit.** The money the attacker takes is the vault's other depositors' DAI,
lost in a sandwich around the strategy's deposit. The attacker buys 86% of `cVault_DAI` at the
fair price (200,000 DAI → 1,342,703 cDAI), stuffs the y-pool with yDAI (1,000,000 DAI → 882,026
yDAI, all swapped into yUSDC/yTUSD/yUSDT), donates its last 39,990 DAI to the strategy and redeems
its cDAI for 234,379 DAI. That empties the vault, so the 38,247 DAI left in the strategy is all
that backs the other depositors' 219,108 cDAI. The attacker then calls the strategy's public
`deposit()`, which turns that DAI into 33,735 yDAI and adds it single-sided to the skewed pool.
The pool mints only 361,386 yCRV, about 11% of the deposit's value, and the attacker's reverse
swaps take the rest. With the fix, the same `add_liquidity` call asks for at least 3,320,034 yCRV,
so Curve reverts with `Slippage screwed you` and the revert unwinds the whole flash-loan
transaction: the attacker gets 0 DAI and the vault's `balance()` stays at 32,636.92 DAI (the
original code drops it to 4,124.22 DAI and hands the attacker 27,136.84 DAI). The floor sits in
`deposit()` itself, so it also covers the other way in: `cVault_DAI.earn()` and the controller's
`earn()` are public too and end in the same `deposit()`, which is why restricting who may call
`deposit()` alone would not be enough.

**Provenance.** [Numen's analysis](https://twitter.com/numencyber/status/1666346419702362112)
(also published [here](https://rivers.chaitin.cn/blog/cq954190lnechd244nhg)) blames the loss on
the changed ratio of the liquidity pool and recommends checking that liquidity is added at a
normal ratio instead of pushing a single coin into the pool. Compounder had been left running
unmaintained since its [December 2020 rug pull](https://rekt.news/deathbed-confessions-c3pr) and
shipped no fix, so the code change is ours: a minimum mint for the strategy's single-sided
`add_liquidity`, with a 1% tolerance. In the untouched pool at the fork block Curve's
`calc_token_amount` values single-sided yDAI deposits of 1 to 100,000 yDAI at 99.97–100.01% of
their value, and the functionality test's real deposit keeps 99.98%, so honest deposits clear the
floor.
The strategy held no yCRV when the attacker redeemed, so
the 234,379 DAI payout did not come from an inflated `get_virtual_price()` (which only moved
from 0.011368 to 0.011405). It came from the attacker's own 39,990 DAI donation, which
`balanceOfWant()` counts in the strategy's value; the attacker got 86% of it back and left the
rest, together with the depositors' DAI, in the strategy for the sandwich.

**Verified with Foundry.** The patched source
([patch/src/StrategyDAICurve.sol](patch/src/StrategyDAICurve.sol)) is compiled with the
on-chain contract's exact compiler settings (Solidity 0.6.12, optimizer 50,000 runs; it
reproduces the deployed bytecode) and etched over the live strategy at the fork block
([patch/runtime/](patch/runtime/0xaf274e912243b19b882f02d731dacd7cd13072d0.hex)).
[test/CompounderFinance_patch.sol](test/CompounderFinance_patch.sol) runs the same attack against
both versions:

```bash
_shared/run_poc.sh 2023-06-CompounderFinance_exp --match-path test/CompounderFinance_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsVault` (control, original code) | PASS: attacker nets 27,136.84 DAI; vault `balance()` 32,636.92 → 4,124.22 DAI for the same 219,108 cDAI |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `Slippage screwed you`; attacker holds 0 DAI; vault `balance()`, DAI and cDAI supply unchanged; strategy still empty |
| `test_patched_depositEarnWithdrawStillWork` (functionality) | PASS: a 10,000 DAI deposit mints cDAI; `earn()`'s two calls (vault → controller, then the controller's public `earn()`) move 40,505.07 DAI into the strategy, which reports 40,495.65 DAI after `deposit()`; the depositor withdraws 9,996.74 DAI |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed strategy. "Go to the fix" jumps to the `add_liquidity` call in
`deposit()`, where Curve rejects the 361,386-yCRV mint.

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
PoCs that fail to compile under a single whole-project `forge build`):

```bash
_shared/run_poc.sh 2023-06-CompounderFinance_exp -vvvvv
```

- RPC: an **Ethereum mainnet archive** endpoint is required (fork block 17,426,064). Pruned
  public RPCs will fail with `header not found` / `missing trie node`.
- Result: `[PASS] testExploit()` with the attacker ending on ~27,136.84 DAI.

Expected tail ([output.txt](output.txt)):

```
Ran 1 test for test/CompounderFinance_exp.sol:ContractTest
[PASS] testExploit() (gas: 3332456)
  Attacker amount of DAI before hack: 0.000000000000000000
  Attacker amount of DAI after hack: 27136.844226131084991970
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*References: PoC `@Analysis` link — https://twitter.com/numencyber/status/1666346419702362112 ;
SlowMist / DeFiHackLabs catalog (Compounder Finance, Ethereum, June 2023).*

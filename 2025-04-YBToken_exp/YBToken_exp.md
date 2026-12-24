# YB Token Exploit — Every Sell Starts a Buy-Back Bot That Accepts Any Price

> **Vulnerability classes:** vuln/defi/slippage · vuln/defi/sandwich-attack · vuln/defi/flash-loan-attack

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated
> PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [sources/YB_042273/YB.sol](sources/YB_042273/YB.sol).
> Victim AMM pair source: [sources/PancakePair_38231F/PancakePair.sol](sources/PancakePair_38231F/PancakePair.sol).

---

## Key info

| | |
|---|---|
| **Loss** | The bot lost all its **27,647.63 BUSD**. The attacker kept **15,261.68 BUSD** of it |
| **Vulnerable contract** | `YB` token — [`0x04227350eDA8Cb8b1cFb84c727906Cb3CcBff547`](https://bscscan.com/address/0x04227350eDA8Cb8b1cFb84c727906Cb3CcBff547#code) and its buy-back bot `0x113F16A3341D32c4a38Ca207Ec6ab109cF63e434` (source not published) |
| **Victim** | The buy-back bot. It traded in the YB/BUSD pair `0x38231F8Eb79208192054BE60Cb5965e34668350A` |
| **Attacker EOA** | [`0x00000000b7da455fed1553c4639c4b29983d8538`](https://bscscan.com/address/0x00000000b7da455fed1553c4639c4b29983d8538) |
| **Attacker contract** | [`0xbdcd584ec7b767a58ad6a4c732542b026dceaa35`](https://bscscan.com/address/0xbdcd584ec7b767a58ad6a4c732542b026dceaa35) |
| **Attack tx** | [`0xe1e7fa81c3761e2698aa83e084f7dd4a1ff907bcfc4a612d54d92175d4e8a28b`](https://bscscan.com/tx/0xe1e7fa81c3761e2698aa83e084f7dd4a1ff907bcfc4a612d54d92175d4e8a28b) |
| **Flash-loan source** | PancakeV3 pool `0x36696169C63e42cd08ce11f5deeBbCeBae652050` (19,200 BUSD, 0.05% fee) |
| **Chain / block / date** | BSC / 48,415,276 (forked at `-1`) / April 2025 |
| **Compiler** | Solidity ^0.8.19 (token), ^0.8.13 (PoC) |
| **Bug class** | An automatic trade without a price limit, which any user can start |

---

## TL;DR

The YB token had a bot that bought YB back whenever somebody sold it. The bot was started by the token itself, in the middle of each sell, and it accepted any price. The attacker first pushed the price up with their own purchases. Then they sold in small parts. Before each part, the bot bought at the high price and pushed it up even more. The attacker sold to the bot until its money was gone.

1. The attacker borrows 19,200 BUSD and buys YB in 66 small steps. The price rises ([output.txt:34](output.txt)).
2. They start to sell. The YB token calls the bot: `swapbuy()` ([output.txt:3358](output.txt)).
3. The bot spends **674.81 BUSD** on YB with a minimum output of **0** ([output.txt:3365](output.txt)).
4. Right after that, the attacker sells at the higher price and takes 559.83 BUSD ([output.txt:3648](output.txt)).
5. This repeats until the bot's **27,647.63 BUSD** are gone. The attacker repays the loan and keeps **15,261.68 BUSD**
   ([output.txt:12598](output.txt)).

---

## Background — what YB does

YB is a BSC token with a PancakeSwap pair and a 5% tax on trades. Its transfer function does many things when somebody sells:

1. It takes the tax.
2. It sells a part of the collected tax for BUSD.
3. It burns a little YB from the pair.
4. It calls the bot.

The bot is a separate contract with its own BUSD. Its job is to support the price: when somebody sells, it buys. At the start of
the attack it had 27,647.63 BUSD ([output.txt:3357](output.txt)). The pair had 17,364.37 BUSD
([output.txt:49](output.txt)).

---

## The vulnerable code

### 1. Every sell starts the bot

```solidity
if (_swapPairList[recipient] && botBuy && !_feeWhiteList[sender] && !swapping) {
    uint256 botUsdtBalance = IERC20(_usdt).balanceOf(address(bot));
    if (botUsdtBalance > 0) {
        swapping = true;
        bot.swapbuy(tAmount - feeAmount);      // ⚠️ the seller decides when the bot trades
        swapping = false;
    }
}
...
_takeTransfer(sender, recipient, tAmount - feeAmount);   // the seller's YB arrives only after the bot's purchase
```
([YB.sol:781-797](sources/YB_042273/YB.sol#L781-L797))

### 2. The bot accepts any price

The source code of the bot is not public, but the trace shows its call:

```
PancakeRouter.swapExactTokensForTokensSupportingFeeOnTransferTokens(
    674.81 BUSD,
    0,              ← minimum output: accept anything
    [BUSD, YB],
    bot, ...)
```
([output.txt:3365](output.txt))

---

## Root cause — why it was possible

**A trade with real money ran inside a user's transfer, without a price limit.** The user could choose the moment and prepare
the price before.

This is a sandwich attack, and the token itself served the bot to the attacker:

| Order | Who | What |
|---|---|---|
| 1 | Attacker | buys YB, the price goes up |
| 2 | Bot | buys YB at this price, the price goes up more |
| 3 | Attacker | sells YB at the top |

Usually an attacker must place their transactions around the victim's transaction. Here all three steps happen in one
transaction, and the attacker can repeat them.

### What is not the cause

- **The burn from the pair.** Each sell also burns a little YB from the pair: 0.22 YB in the first sell
  ([output.txt:3346](output.txt)). This is a bad design, but it doesn't pay for this attack. Our test keeps the burn and removes
  only the bot: the same trades then *lose* 1,947.23 BUSD.
- **Direct swaps in the pair.** The attacker calculated the output amounts themselves and called `swap()` without the router. The
  pair checked them as usual. They got what the formula allows, not more.
- **The money of the liquidity providers.** The pair had 17,364 BUSD before and 24,709 BUSD after
  ([output.txt:12573](output.txt)). It gained. Only the bot lost.

---

## Preconditions

- The bot is active and has BUSD.
- The seller isn't on the token's list of addresses without a fee.
- Capital to raise the price: a flash loan of 19,200 BUSD.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | BUSD in the pair | BUSD of the bot | Trace |
|---|---|---:|---:|---|
| 0 | Start | 17,364 | 27,648 | [output.txt:49](output.txt), [output.txt:3357](output.txt) |
| 1 | Buy 66 times for 290.91 BUSD each. Each time the YB goes to a new contract | 36,564 | 27,648 | [output.txt:35-70](output.txt) |
| 2 | First sell: the tax is sold and 0.22 YB is burned | 36,484 | 27,648 | [output.txt:3273-3352](output.txt) |
| 3 | **The bot buys 2.52 YB for 674.81 BUSD** | 37,158 | 26,973 | [output.txt:3358-3392](output.txt) |
| 4 | The attacker's 2.10 YB arrive. They take 559.83 BUSD | 36,599 | 26,973 | [output.txt:3401](output.txt), [output.txt:3648](output.txt) |
| … | 65 more sells. The bot buys until its BUSD is gone | | 0 | last purchase: [output.txt:9484](output.txt) |
| 5 | End | 24,709 | 0 | [output.txt:12573](output.txt) |
| 6 | Repay the flash loan: 19,209.60 BUSD | | | [output.txt:12580](output.txt) |

### Profit accounting (BUSD)

| Where did the bot's money go? | BUSD |
|---|---:|
| Attacker | 15,261.68 |
| The pair | 7,344.53 |
| Flash loan fee | 9.60 |
| Tax wallets of the token (the rest) | about 5,032 |
| **Total: the bot's loss** | **27,647.63** |

---

## Diagrams

### Sequence of one full attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant Y as YB token
    participant B as Bot
    participant P as YB/BUSD pair

    A->>P: buy YB 66 times, the price goes up
    loop 66 times
        A->>Y: send YB to the pair
        rect rgb(255,235,238)
        Y->>B: swapbuy()
        B->>P: buy YB, minimum output 0
        Note over P: the price goes up more
        end
        Y->>P: the attacker's YB arrives
        P-->>A: BUSD at the high price
    end
    A->>A: repay 19,209.60, keep 15,261.68 BUSD
```

### A sandwich inside one transfer

```mermaid
flowchart LR
    A1["Attacker buys<br/>price up"] --> B["Bot buys<br/>any price is fine"]
    B --> A2["Attacker sells<br/>at the top"]
    A2 -->|"again"| B

    style B fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Remediation

1. **Don't trade inside a token transfer.** Start the bot in its own transaction. Then a user can't choose the moment.
2. **Set a minimum output.** Calculate it from an average price or an oracle, not from the current price of the pair.
3. **Limit the bot.** For example: one purchase per block and a maximum amount per day.
4. **Send bot transactions privately.** A public transaction with a loose limit can be sandwiched too.
5. **Don't burn tokens from the pair.** It didn't cause this loss, but it has emptied other pools.

---

## Fix

**Stop triggering the buy-back bot from inside YB transfers.** `_tokenTransfer()` no longer calls
`bot.swapbuy()` on every sell and `bot.swapsell()` on every buy. Nothing else changes: the sell
tax, `swapTokenForFund()` and its pool burn, the storage layout (`bot`, `botBuy`, `botSell`,
`swapping` stay) and the external interface (`setBot` / `setBuyAndSell` still exist) are untouched.

```diff
                 swapTokenForFund(numTokensSellToFund, contractSellAmount);
             }
-            if (
-                _swapPairList[recipient] && botBuy && !_feeWhiteList[sender] && !swapping
-            ) {
-                uint256 botUsdtBalance = IERC20(_usdt).balanceOf(address(bot));
-                if (botUsdtBalance > 0) {
-                    swapping = true;
-                    bot.swapbuy(tAmount - feeAmount);
-                    swapping = false;
-                }
-            }
-            if (_swapPairList[sender] && botSell && !_feeWhiteList[recipient] && !swapping) {
-                swapping = true;
-                bot.swapsell(tAmount - feeAmount);
-                swapping = false;
-            }
         }
         _takeTransfer(sender, recipient, tAmount - feeAmount);
     }
```

**Why it stops the exploit.** In the trace, every attacker sell makes YB call the bot
(`0x113F16…`, the PoC header's "vulnerable contract") *before* the attacker's YB is credited to the
pair. The bot buys YB back at the pair's current price with no slippage limit: on the first sell it
spends 674.8 BUSD of its own. The attacker had already pumped that price with its 66 buys, and then
swaps BUSD out of the pair right after the bot's buy. Over the 66 sells the bot's 27,647.63 BUSD
goes to 0 and the attacker keeps 15,261.68 BUSD. With the hook removed the bot never trades inside
the attacker's transaction. The same 66 buys + 66 sells are then a plain round trip through a taxed
pair that loses 1,947.23 BUSD, so the 19,209.6 BUSD flash-loan repayment reverts with
`BEP20: transfer amount exceeds balance` and nothing is drained.

**Provenance.** Verichains' post-mortem ([YB token hack analysis](https://blog.verichains.io/p/yb-token-hack-analysis))
gives the root cause as the missing slippage protection on the bot swaps that YB's
`_tokenTransfer` triggers automatically, and recommends slippage protection and avoiding automatic
buy/sell logic in the contract. No fixed YB redeploy was found, and the bot is unverified, so its
swap cannot be given a minimum output; the code change is ours: YB stops firing the bot from its
transfer hook (an operator can still run the bot in its own transactions, with its own limits).
The uncompensated burn-from-pool + `sync()` in
`swapTokenForFund` is left in place by this patch and, on its own, does not make the attack
profitable (the round trip loses 1,947.23 BUSD); the BUSD the attacker took came from the bot, not
from the pool's LPs (the pair's BUSD reserve ends the original attack at 24,708.90, up from
17,364.37).

**Verified with Foundry.** The patched source ([patch/src/YB.sol](patch/src/YB.sol)) is compiled
with the on-chain contract's exact compiler settings, immutables carried over, and etched over the
live `YB` at the fork block ([patch/runtime/](patch/runtime/0x04227350eda8cb8b1cfb84c727906cb3ccbff547.hex)).
[test/YBToken_patch.sol](test/YBToken_patch.sol) runs the PoC's attack (deployed with CREATE2,
because the PoC's own CREATE address already holds code in the recorded fork state) against both
versions:

```bash
_shared/run_poc.sh 2025-04-YBToken_exp --match-path test/YBToken_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_botSandwichedForProfit` (control, original code) | PASS: attacker profit 15,261.68 BUSD; bot BUSD 27,647.63 → 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `BEP20: transfer amount exceeds balance`; attacker 0 BUSD, bot and pair keep their BUSD |
| `test_patched_roundTripLosesMoney` (same buys and sells, loan handed over) | PASS: the round trip loses 1,947.23 BUSD; the bot does not trade |
| `test_patched_routerBuyAndSellStillWork` (functionality) | PASS: a router buy (60 BUSD → 0.9538 YB) and a taxed sell of half (→ 26.98 BUSD) work; the bot stays idle |

The PoC's own `testPoC()` fails before the attack with `CreateCollision` (its attack contract's
CREATE address already has code in `anvil_state.json`), with or without the patch test.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops on the attacker's first sell, where the
transfer now completes without the bot buying YB back.

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail to whole-compile under `forge test`):

```bash
_shared/run_poc.sh 2025-04-YBToken_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (block ~48.4M). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block; the default
  `onfinality` public endpoint rate-limits (HTTP 429) and was swapped out.
- Result: `[PASS] testPoC()` with `Profit: 15261 BUSD`.

Expected tail:

```
Ran 1 test for test/YBToken_exp.sol:YBToken_exp
[PASS] testPoC() (gas: 21439151)
  Profit: 15261 BUSD
Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 152.00s
```

---

*Reference: DeFiHackLabs `src/test/2025-04/YBToken_exp.sol`; PoC author [@rotcivegaf](https://twitter.com/rotcivegaf).
Loss figure from the PoC header: 15,261.68 BUSD, matched to the wei by the live fork trace.*

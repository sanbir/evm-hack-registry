# BurgerSwap (Demax) Exploit — The Pair Lost Its x*y=k Check, So an Old Price Quote Still Got Paid

> **Vulnerability classes:** vuln/logic/missing-check · vuln/reentrancy/cross-function · vuln/defi/invariant-violation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many
> unrelated PoCs that do not compile together, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified source of the router: [DemaxPlatform.sol](sources/DemaxPlatform_Bf6527/DemaxPlatform.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~**$3.2M** — attacker walked off with **110,564 BURGER + 2,398 WBNB** (net) after repaying a 6,065 WBNB flash loan |
| **Vulnerable contract** | `DemaxPair` BURGER/WBNB — [`0x7ac55ac530f2C29659573Bde0700c6758D69e677`](https://bscscan.com/address/0x7ac55ac530f2C29659573Bde0700c6758D69e677) (`token0 = BURGER`, `token1 = WBNB`), called through the router `DemaxPlatform` — [`0xBf6527834dBB89cdC97A79FCD62E6c08B19F8ec0`](https://bscscan.com/address/0xBf6527834dBB89cdC97A79FCD62E6c08B19F8ec0#code) |
| **Victim pool** | the same BURGER/WBNB pair |
| **Flash-loan source** | PancakeSwap USDT/WBNB pair — `0x16b9a82891338f9bA80E2D6970FddA79D1eb0daE` |
| **Attacker EOA** | `0x6c9f2b95ca3432e5ec5bcd9c19de0636a23a4994` |
| **Attacker contract** | `0xae0f538409063e66ff0e382113cb1a051fc069cd` |
| **Attack tx** | [`0xac8a739c1f668b13d065d56a03c37a686e0aa1c9339e79fcbc5a2d0a6311e333`](https://bscscan.com/tx/0xac8a739c1f668b13d065d56a03c37a686e0aa1c9339e79fcbc5a2d0a6311e333) |
| **Chain / block / date** | BSC / 7,781,159 / **May 28, 2021** |
| **Compiler** | Solidity **v0.6.6** (`DemaxPlatform`, optimizer 200 runs) |
| **Bug class** | Missing invariant check in an AMM pair, reached through a reentrant router |

---

## TL;DR

BurgerSwap is a copy of Uniswap V2. In Uniswap, a pair checks after every trade that the product of its two balances
didn't fall (`x*y=k`). **BurgerSwap's pair doesn't have this check.** It pays any amount that the router asks for, if it
receives at least something. The router normally asks for a fair amount. But it calculates this amount at the beginning
and calls the input token after that. The attacker used their own fake token, and it made another trade at this moment.
The price changed, but the router still asked for the old amount, and the pair paid.

1. The attacker borrows 6,047 WBNB and buys 92,677 BURGER. The pool now has 9,068 WBNB
   ([output.txt:75-76](output.txt)).
2. They create a FAKE token and a FAKE/BURGER pool ([output.txt:433](output.txt)).
3. They ask the router to swap FAKE → BURGER → WBNB ([output.txt:532](output.txt)). The router calculates the result:
   4,478.57 WBNB. Then it calls `FAKE.transferFrom()`.
4. This function sells 45,452 BURGER for **4,478.57 WBNB** in a normal trade ([output.txt:595-596](output.txt)). The pool
   has 4,607 WBNB left.
5. The first swap continues with its old number. It sells another 45,452 BURGER for another **4,478.57 WBNB**. At the new
   price they are worth only about 1,524 WBNB. The pair pays, and has **128.76 WBNB** left
   ([output.txt:811-812](output.txt)).
6. The attacker buys BURGER cheaply, repays the loan and keeps **2,398 WBNB and 110,564 BURGER**.

---

## Background — what DemaxPlatform does

BurgerSwap has a router, `DemaxPlatform`, and one `DemaxPair` contract for each pool. Only the router may call
`DemaxPair.swap()`. There are three differences from Uniswap V2:

- **The pair has no `k` check.** Its authors relied on the router to ask for correct amounts.
- **The router pays its fee separately**, with `swapFee()`.
- **The router tells a listener contract about each transfer.**

Anyone can add a token and create a pool for it.

The pool before the attack ([output.txt:41](output.txt)):

| | |
|---|---|
| BURGER | 139,388.56 |
| WBNB | 3,038.76 |

---

## The vulnerable code

### 1. The pair doesn't check the product

```solidity
function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external onlyPlatform lock {
    ...
    if (amount0Out > 0) _safeTransfer(_token0, to, amount0Out);
    if (amount1Out > 0) _safeTransfer(_token1, to, amount1Out);
    ...
    require(amount0In > 0 || amount1In > 0, 'DEMAX PAIR : INSUFFICIENT_INPUT_AMOUNT');
    // ⚠️ Uniswap V2 checks here that balance0 * balance1 didn't fall. This line is missing.
    _update(balance0, balance1, _reserve0, _reserve1);
```
([DemaxPair.sol:752-781](patch/src/DemaxPair.sol#L752-L781); this copy already has the check that the Fix section adds)

### 2. The router calculates first and calls the token later

```solidity
amounts = _getAmountsOut(amountIn, path, percent);   // the result for all steps, with the reserves of now
...
_innerTransferFrom(path[0], msg.sender, pair, ...);  // ⚠️ calls FAKE.transferFrom(): the attacker's code
_swap(amounts, path, to);                            // uses the old amounts
```
([DemaxPlatform.sol:802-823](sources/DemaxPlatform_Bf6527/DemaxPlatform.sol#L802-L823))

```solidity
uint256 amountOut = amounts[i + 1];
...
IDemaxPair(...).swap(amount0Out, amount1Out, to, new bytes(0));
```
([DemaxPlatform.sol:744-768](sources/DemaxPlatform_Bf6527/DemaxPlatform.sol#L744-L768))

---

## Root cause — why it was possible

**The pair trusts the router completely.** In Uniswap V2, the router also calculates all amounts first, and it also calls
unknown tokens. This is safe there, because the pair has the last word. If the price moved, the `k` check fails and the
trade is cancelled. BurgerSwap removed this protection.

The product of the two reserves shows what happened:

| Moment | BURGER | WBNB | Product |
|---|---:|---:|---:|
| Before the trade inside `FAKE` | 46,618 | 9,085.89 | 423.6 million |
| After it: a fair trade | 91,934 | 4,607.32 | 423.6 million |
| After the old amount was paid | 137,386 | 128.76 | **17.7 million** |

The third row can't exist in a pool with a `k` check.

**The reentrancy is the way in, not the hole.** The attacker needs it because only the router may call the pair. Something
must make the router ask for a wrong amount, and a second trade in the middle of the first one does this.

### What is not the cause

- **The missing reentrancy lock in the router, alone.** Uniswap's V2 router has no such lock either. A lock would have
  stopped this attack, but the pair would still pay every amount that the router asks for.
- **The first large purchase.** The attacker paid the fair price. It only put more WBNB into the pool, so there was more to
  take.
- **The flash loan.** It's only the money for the attack.

---

## Preconditions

- Anyone can create a token and a pool for it ([output.txt:265-472](output.txt)).
- The router calls the input token after it has calculated the amounts.
- About 6,000 WBNB for some seconds. A PancakeSwap flash swap gives it for a 0.3% fee.

---

## Attack walkthrough (with on-chain numbers from the trace)

The amounts are the reserves of the BURGER/WBNB pair.

| # | Step | BURGER | WBNB | Trace |
|---|---|---:|---:|---|
| 0 | Start | 139,388.56 | 3,038.76 | [output.txt:41](output.txt) |
| 1 | Borrow 6,047.13 WBNB from PancakeSwap | — | — | [output.txt:16](output.txt) |
| 2 | Buy 92,677 BURGER for 6,029 WBNB | 46,711.51 | 9,067.75 | [output.txt:75](output.txt) |
| 3 | The router collects its fees | 46,618.43 | 9,085.89 | [output.txt:171](output.txt) |
| 4 | Create the FAKE/BURGER pool with 45,452 BURGER | — | — | [output.txt:433](output.txt) |
| 5 | Start the swap FAKE → BURGER → WBNB; the result is calculated now | — | — | [output.txt:532](output.txt) |
| 6 | **Inside `FAKE.transferFrom()`: sell 45,452 BURGER for 4,478.57 WBNB** | 91,934.08 | 4,607.32 | [output.txt:595](output.txt) |
| 7 | The first swap continues: 45,452 BURGER leave the FAKE pool | — | — | [output.txt:765](output.txt) |
| 8 | **The same 4,478.57 WBNB are paid again** | 137,386.08 | **128.76** | [output.txt:811](output.txt) |
| 9 | Buy 108,791 BURGER for 492 WBNB | 28,458.72 | 620.96 | [output.txt:1072](output.txt) |
| 10 | Repay 6,065.33 WBNB | — | — | [output.txt:1256](output.txt) |

The two payments are equal up to the twelfth decimal: 4,478.568384980737… WBNB ([output.txt:596](output.txt),
[output.txt:812](output.txt)). The second one should have been about 1,524 WBNB
(4,607.32 × 45,452 / (91,934 + 45,452)).

---

## Profit / loss accounting

| Item | WBNB |
|---|---:|
| Flash-loan borrowed | 6,047.13 |
| Flash-loan repaid (0.3% fee) | 6,065.33 |
| WBNB pulled from pool: 2 × 4,478.57 | 8,957.14 |
| WBNB spent pumping (step 2) | 6,028.99 |
| WBNB spent on buyback (step 9) | 492.20 |
| **Net WBNB kept** | **≈ 2,398.13** |
| **BURGER kept** | **110,564.05** |

The test prints the result:

```
BURGER exploited: 110564
WBNB exploited: 2398
```

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant R as Router
    participant F as FAKE token
    participant P as BURGER/WBNB pair

    A->>R: buy 92,677 BURGER for 6,047 WBNB
    A->>R: swap FAKE to BURGER to WBNB
    Note over R: calculates 4,478.57 WBNB
    R->>F: transferFrom()
    F->>A: calls enter()
    A->>R: sell 45,452 BURGER
    R->>P: swap, 4,478.57 WBNB out
    Note over P: fair trade, 4,607 WBNB left
    rect rgb(255,235,238)
    R->>P: swap, 4,478.57 WBNB out (old number)
    Note over P: no k check, 128.76 WBNB left
    end
    P-->>A: 4,478.57 WBNB
    A->>R: buy cheap BURGER
```

### Pool state evolution (BURGER/WBNB victim pair)

```mermaid
flowchart LR
    S0["Before the attack<br/>139,389 BURGER<br/>3,039 WBNB"] --> S1["After the purchase<br/>46,618 BURGER<br/>9,086 WBNB"]
    S1 --> S2["After the fair sale<br/>91,934 BURGER<br/>4,607 WBNB"]
    S2 --> S3["After the old quote<br/>137,386 BURGER<br/>129 WBNB"]

    style S0 fill:#e3f2fd,stroke:#1565c0
    style S2 fill:#fff3e0,stroke:#ef6c00
    style S3 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

### The check that is missing

```mermaid
flowchart TD
    A["The router asks for 4,478.57 WBNB"] --> B["The pair sends them"]
    B --> C{"Did the pair receive anything?"}
    C -->|"yes: 45,452 BURGER"| D["BurgerSwap: trade accepted"]
    C -.->|"Uniswap V2 asks one more question"| E{"Is x*y still at least k?"}
    E -.->|"no: 17.7M is less than 423.6M"| F["Trade cancelled"]

    style D fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style F fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Put the `k` check back into the pair.** One line, see the Fix section. A pair must protect itself and trust nobody,
   not even its own router.
2. **Add a reentrancy lock to the router.** This is a good second layer.
3. **Treat every token as unknown code.** `transferFrom()` can do anything. Don't use numbers from before the call after it.
4. **When you copy a protocol, don't remove a check that you don't understand.** Compare your copy with the original and
   explain each difference.
5. **Test the pair alone.** A test that asks the pair for too much would have failed at once.

---

## Fix

**Restore the constant-product (x*y=k) check in DemaxPair.swap().** `DemaxPair.swap()` gets one
line after it has paid out and measured its new balances:
`require(balance0 * balance1 >= reserve0 * reserve1, 'DEMAX PAIR : K')`. This is the check Uniswap
V2's pair makes and BurgerSwap's fork left out. Nothing else changes: no storage layout change,
no interface change, and `DemaxPlatform` (the router) is untouched.

```diff
         uint256 _amount0Out = amount0Out;
         uint256 _amount1Out = amount1Out;
         require(amount0In > 0 || amount1In > 0, 'DEMAX PAIR : INSUFFICIENT_INPUT_AMOUNT');
+        require(balance0.mul(balance1) >= uint256(_reserve0).mul(_reserve1), 'DEMAX PAIR : K'); // FIX: constant-product check
         _update(balance0, balance1, _reserve0, _reserve1);
         emit Swap(msg.sender, amount0In, amount1In, _amount0Out, _amount1Out, to);
     }
```

**Why it stops the exploit.** The re-entrant `BURGER -> WBNB` swap inside `FAKE.transferFrom` is
an ordinary, correctly priced swap, and it still goes through (pool 9,067 → ~4,607 WBNB). The
damage comes next: the resumed cached hop sends 45,452 BURGER into the pool and asks for the
~4,478 WBNB quoted before the re-entrancy. The unpatched pair pays it, because it checks only that
*some* input arrived. Paying it would leave ~137,386 BURGER × ~128 WBNB, far below the reserves'
product, so the patched pair reverts with `DEMAX PAIR : K`. The revert unwinds the whole
flash-loan transaction: the pool keeps its 3,038.76 WBNB and the attacker gets nothing.

**Provenance.** Post-incident analyses place the root cause in the pair. rekt.news
([BurgerSwap - REKT](https://rekt.news/burgerswap-rekt/)) names the missing x*y=k check, and
The Block quotes Uniswap's Hayden Adams saying a line had been removed from the Uniswap
V2 code. BurgerSwap's response was operational: it paused swaps and announced a compensation plan.
No fix commit or patched redeploy was found, so the code change is ours. It is the Uniswap V2 K line
without the 0.3% fee adjustment, because `DemaxPlatform` quotes outputs with a fee-free
`getAmountOut` and collects its swap fee separately through `swapFee()`. Honest swaps therefore
always satisfy the check. The patch is etched over the victim BURGER/WBNB pair only; for the
protocol it belongs in the factory's pair code. The re-entrancy guard in Remediation item 2 would
also stop this PoC, but it would leave the pair paying out whatever the platform asks.

**Verified with Foundry.** The patched source ([patch/src/DemaxPair.sol](patch/src/DemaxPair.sol))
is compiled with the on-chain pair's exact compiler settings (solc 0.6.6, optimizer 200 runs; the
original source reproduces the deployed bytecode) and etched over the pair at the fork block
([patch/runtime/](patch/runtime/0x7ac55ac530f2c29659573bde0700c6758d69e677.hex)).
[test/BurgerSwap_patch.sol](test/BurgerSwap_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2021-05-BurgerSwap_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPool` (control, original code) | PASS: pool WBNB 3,038.76 → 622.44; attacker keeps 2,398.13 WBNB + 110,564.05 BURGER |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `DEMAX PAIR : K`; pool keeps 3,038.76 WBNB, reserves unchanged, attacker 0 WBNB |
| `test_patched_honestSwapsStillWork` (pool still works) | PASS: 10 WBNB → 455.83 BURGER → 9.94 WBNB, each leg pays the router's quote and k never falls |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pair. "Go to the fix" stops on the K check in the third swap, where
the stale cached hop is refused.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has
many unrelated PoCs that fail to compile together under one `forge test` build):

```bash
_shared/run_poc.sh 2021-05-BurgerSwap_exp --mt testExploit -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 7,781,159 is from May 2021).
  `foundry.toml` uses `https://bsc-mainnet.public.blastapi.io`, which serves historical state at
  that block; most pruned public BSC RPCs fail here with `header not found` / `missing trie node`.
- Result: `[PASS] testExploit()` with `BURGER exploited: 110564` and `WBNB exploited: 2398`.

Expected tail:

```
Ran 1 test for test/BurgerSwap_exp.sol:Exploit
[PASS] testExploit() (gas: 7277280)
Logs:
  BURGER exploited: 110564
  WBNB exploited: 2398
```

---

*References:*
- *Lunaray — BurgerSwap attack analysis: https://lunaray.medium.com/burgerswap-attack-analysis-c0345541d69*
- *QuillAudits — BurgerSwap flash-loan attack analysis: https://quillhashteam.medium.com/burgerswap-flash-loan-attack-analysis-888b1911daef*
- *SlowMist Hacked — https://hacked.slowmist.io/ (BurgerSwap, BSC, ~$3.2M).*

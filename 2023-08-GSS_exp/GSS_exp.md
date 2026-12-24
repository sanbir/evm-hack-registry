# GSS Exploit — A Transfer Between the Token's Two Pools Runs Twice → Free GSS Drains USDT

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/accounting/double-count · vuln/defi/pair-reserve-desync

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many
> unrelated PoCs that do not whole-compile under `forge test`, so this one was
> extracted standalone).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [GSS.sol](sources/GSS_37e42B/GSS.sol) and
> [PancakePair.sol](sources/PancakePair_1ad2cB/PancakePair.sol).

---

## Key info

| | |
|---|---|
| **Loss** | **~$24,883** — 24,883.45 USDT extracted (flash-loaned 30,000 USDT, repaid in full, net profit) |
| **Vulnerable contract** | `GSS` token — [`0x37e42B961AE37883BAc2fC29207A5F88eFa5db66`](https://bscscan.com/address/0x37e42B961AE37883BAc2fC29207A5F88eFa5db66#code) |
| **Victim pools** | GSS/USDT pair `0x1ad2cB3C2606E6D5e45c339d10f81600bdbf75C0` and GSS/GSSDAO pair `0xB4F4cD1cc2DfF1A14c4Aaa9E9434A92082855C64` (both PancakeSwap V2 pairs) |
| **Attacker EOA** | `0x84f37f6cc75ccde5fe9ba99093824a11cfdc329d` |
| **Attacker contract** | `0x69ed5b59d977695650ec4b29e61c0faa8cc0ed5c` |
| **Attack tx** | `0x4f8cb9efb3cc9930bd38af5f5d34d15ce683111599a80df7ae50b003e746e336` |
| **Chain / block / date** | BSC / fork at 31,108,558 (`31_108_559 - 1`) / ~Aug 24, 2023 |
| **Flash-loan source** | DODO DPPOracle pool `0x9ad32e3054268B849b84a8dBcC7c8f7c52E4e69A` (30,000 USDT, fee-free) |
| **Compiler (GSS)** | Solidity v0.8.18, optimizer 1 run (PoC harness built with 0.8.34) |
| **Bug class** | Two `if` blocks that should be exclusive: a transfer from one GSS pair to the other matches both, and each one moves the full amount |

---

## TL;DR

GSS had two trading pools and separate code for transfers that touch each one. A transfer from one pool straight to the other matched both pieces of code, and each moved the full amount. So the tokens were moved twice. The attacker used this to empty the GSS side of the main pool and collect the doubled tokens, then sold them for a profit of 24,883 USDT.

The code in question is in [`_transfer`](sources/GSS_37e42B/GSS.sol#L785-L810). `processPair0` handles the GSS/USDT pair and
`processPair1` handles the GSS/GSSDAO pair. The second check is a plain `if` where it needed to be an `else if`.

1. The attacker borrows 30,000 USDT in a free flash loan, buys 725,246 GSS and sends 707,162 GSS to the GSS/USDT
   pair. That GSS is extra from the pair's point of view: 671,804 above its recorded reserve, after fees.
2. They call `skim(GSS/GSSDAO pair)` on the GSS/USDT pair. `skim()` sends extra tokens to any address, here the other
   pair. This is the transfer that runs twice: **638,214 GSS** arrives, and then **638,214 GSS** arrives again
   ([output.txt:1902](output.txt#L1902), [1942](output.txt#L1942)).
3. The second move came out of the GSS/USDT pair's real reserve. It should hold 708,162 GSS and is left with 36,357.
   The attacker calls `sync()` so the pair accepts that number. GSS is now about 19 times more expensive there.
4. They call `skim(attacker)` on the GSS/GSSDAO pair and collect the doubled tokens.
5. They sell 1,232,737 GSS for 54,883 USDT and repay the loan. Profit: **24,883.45 USDT**.

---

## Background — what GSS does on every transfer

`GSS` ([GSS.sol:484-1139](sources/GSS_37e42B/GSS.sol#L484-L1139)) overrides ERC20
`_transfer`. Any transfer where `from` or `to` is `uniswapV2Pair0` (the GSS/USDT
pair) is routed into `processPair0`
([GSS.sol:812-842](sources/GSS_37e42B/GSS.sol#L812-L842)):

```solidity
function processPair0(address from, address to, uint amount) private {
    uint256 contractTokenBalance = balanceOf(address(this));
    bool overMinTokenBalance = contractTokenBalance >= numTokensSellToSwap0; // 1000 GSS
    if (overMinTokenBalance && !swapping && from != uniswapV2Pair0) {
        swapAndDividend0(numTokensSellToSwap0);   // router round-trip, sells fee GSS
    }
    bool takeFee = !swapping;
    if (_isExcludedFromFees[from] || _isExcludedFromFees[to]) takeFee = false;
    _tokenTransfer0(from, to, amount, takeFee);   // applies fees / airdrop / burn
    ...
}
```

`_tokenTransfer0` ([GSS.sol:975-1016](sources/GSS_37e42B/GSS.sol#L975-L1016)) takes
the fees and then moves the rest to the receiver. The important line is the last
one, because this function completes the transfer by itself:

```solidity
function _tokenTransfer0(address sender, address recipient, uint256 amount, bool takeFee) private {
    if (takeFee) {
        ...  // three tiny airdrops from the token contract's own balance
        if (feeToThis > 0)    { super._transfer(sender, address(this), feeAmount);            amount -= feeAmount; }
        if (feeToHolders > 0) { super._transfer(sender, address(dividendTracker), feeAmount); amount -= feeAmount; }
        if (feeToBurn > 0)    { super._transfer(sender, address(0xdead), feeAmount);          amount -= feeAmount; }
    }
    super._transfer(sender, recipient, amount);       // moves the remaining 95%
}
```

The fees add up to 5% and come out of the amount sent. They don't create any tokens.

GSS has a second pair with its own copy of this logic. `uniswapV2Pair0` is GSS/USDT, the pool with real money in it.
`uniswapV2Pair1` is GSS/GSSDAO, handled by `processPair1` and `_tokenTransfer1`
([GSS.sol:1018-1053](sources/GSS_37e42B/GSS.sol#L1018-L1053)). `_tokenTransfer1` also ends by moving the remaining amount.

---

## The vulnerable code

### 1. Two checks that both match (the bug)

```solidity
function _transfer(address from, address to, uint256 amount) internal override {
    ...
    if (from == uniswapV2Pair0 || to == uniswapV2Pair0) {
        processPair0(from, to, amount);     // moves the tokens
    }

    if (from == uniswapV2Pair1 || to == uniswapV2Pair1) {   // ⚠️ should be "else if"
        processPair1(from, to, amount);     // moves the tokens again
    }
    ...
}
```
[GSS.sol:799-805](sources/GSS_37e42B/GSS.sol#L799-L805)

For an ordinary buy or sell, only one of the two conditions is true. For a transfer **from pair 0 to pair 1**, both
are. Each branch takes its fees and then calls `super._transfer(sender, recipient, amount)`
([line 1015](sources/GSS_37e42B/GSS.sol#L1015) and [line 1052](sources/GSS_37e42B/GSS.sol#L1052)).

### 2. How to make one pair send tokens to the other: `skim()`

A pair never sends tokens to another pair by itself. PancakeSwap's `skim()` lets anyone choose the receiver
([PancakePair.sol:481-491](sources/PancakePair_1ad2cB/PancakePair.sol#L481-L491)):

```solidity
// force balances to match reserves
function skim(address to) external lock {
    _safeTransfer(_token0, to, IERC20(_token0).balanceOf(address(this)).sub(reserve0));
    _safeTransfer(_token1, to, IERC20(_token1).balanceOf(address(this)).sub(reserve1));
}

// force reserves to match balances
function sync() external lock {
    _update(IERC20(token0).balanceOf(address(this)), IERC20(token1).balanceOf(address(this)), reserve0, reserve1);
}
```
(shortened)

Both functions are standard and work as designed. `skim()` asked for **one** transfer of 671,804 GSS. The token
executed two.

---

## Root cause — why it was possible

**`_transfer` executes a pair-to-pair transfer twice.** The two branches were written as if they could never both
apply, but nothing made sure of that.

The numbers in the trace add up exactly:

| GSS/USDT pair | GSS |
|---|---:|
| Balance before `skim()` ([output.txt:1889](output.txt#L1889)) | 1,379,966.21 |
| First move, fees included | −671,804.23 |
| Second move, fees included | −671,804.23 |
| **Balance after** ([Sync 1976](output.txt#L1976)) | **36,357.74** |
| Balance if the transfer had run once | 708,161.97, exactly its recorded reserve |

The GSS/GSSDAO pair received 2 × 638,214.02 = **1,276,428.04 GSS**, and that is exactly what the next `skim()` paid
the attacker ([output.txt:1983](output.txt#L1983)).

So the damage has two parts. The attacker collects tokens that belonged to the GSS/USDT pool, and the pool that lost
them now quotes a much higher price. The attacker sells the pool's own GSS back to it at that price.

GSS's transfer fees did not cause this. They only make the attack slightly less profitable. The same bug would exist
with all fees set to zero, because both branches move the amount even when no fee is taken.

---

## Preconditions

- GSS has **two** registered pairs (GSS/USDT and GSS/GSSDAO), each with its own branch in `_transfer`.
- `skim()` and `sync()` are the unmodified, permissionless PancakeSwap V2
  primitives — no access control.
- Working capital in USDT to seed the GSS buy. The attacker sourced it from a
  **fee-free DODO flash loan** (30,000 USDT), fully repaid intra-transaction, so
  the attack is effectively capital-free.

---

## Attack walkthrough (with on-chain numbers from the trace)

In the GSS/USDT pair, `token0 = GSS`, `token1 = USDT`, so `reserve0 = GSS` and
`reserve1 = USDT`. All figures below are read directly from the `Sync` events,
`balanceOf` static-calls, and `getReserves` returns in
[output.txt](output.txt).

The whole attack runs inside `DPPFlashLoanCall`
([GSS_exp.sol:37-50](test/GSS_exp.sol#L37-L50)).

| # | Step (trace line) | GSS/USDT pair: GSS bal / reserve0 (GSS) | GSS/USDT USDT | Effect |
|---|---|---|---|---|
| 0 | **Flash-loan 30,000 USDT** from DODO ([1588](output.txt#L1588)) | reserve0 ≈ 1,470,579 GSS | 27,719 (reserve1); 57,719 actual | 30k USDT delivered to attacker. |
| 1 | **swap 30,000 USDT → GSS** via router ([1601](output.txt#L1601)) | bal 707,162 / reserve0 707,162 ([Sync 1690](output.txt#L1690)) | 57,719 | Attacker receives **725,246 GSS** ([1697](output.txt#L1697)). Pool GSS balance now == reserve0. |
| 2 | **`GSS.transfer(pair0, 707,162 GSS)`** ([1700](output.txt#L1700)) → a normal sell-side transfer, 5% fee | **bal 1,379,966** / reserve0 still 708,161 (stale) | 57,665 | The attacker's own GSS now sits above the pair's recorded reserve0, ready to be skimmed. |
| 3 | **`pair0.skim(GSS_GSSDAO_POOL)`** ([1886](output.txt#L1886)) → asks for one transfer of **671,804 GSS** to the GSSDAO pair. GSS runs it twice, each time delivering 638,214 GSS ([1902](output.txt#L1902), [1942](output.txt#L1942)) | bal drops to **36,357**, far below reserve0 708,161 | — | GSSDAO pair GSS balance inflates to **2,104,798 GSS** ([1981](output.txt#L1981)). |
| 4 | **`pair0.sync()`** ([1965](output.txt#L1965)) | reserve0 reset to current bal = **36,357 GSS** ([Sync 1976](output.txt#L1976)) | 57,665 | The pair accepts the loss. GSS now costs about 19× more USDT here. |
| 5 | **`GSS_GSSDAO_POOL.skim(attacker)`** ([1980](output.txt#L1980)) → pays `balanceOf(gssdao) − reserve0(gssdao)` = **1,276,428 GSS** to the attacker ([1983](output.txt#L1983)) | — | — | Attacker GSS balance jumps to **1,232,737 GSS** ([2044](output.txt#L2044)) — a net **+507,491 GSS** vs the 725,246 it started step 1 with. |
| 6 | **swap 1,232,737 GSS → USDT** via router ([2050](output.txt#L2050), final swap [2222](output.txt#L2222)) | reserve0 1,208,458 / bal 1,208,458 ([Sync 2233](output.txt#L2233)) | drained to **1,755 USDT** | Attacker receives **54,883.44 USDT** ([2238](output.txt#L2238)). |
| 7 | **Repay 30,000 USDT** to DODO ([2241](output.txt#L2241)) | — | — | Loan closed; **net 24,883.45 USDT** retained ([2247](output.txt#L2247)). |

### Where the extra GSS comes from

No GSS is created. The extra 638,214 GSS that reaches the GSSDAO pair, plus a second round of fees, is taken from the
GSS/USDT pool's own reserve. The attacker put 707,162 GSS into that pool in step 2 and has 1,214,653 GSS more after
step 5. In step 6 they sell it into a pool that has only 36,357 GSS left.

### Profit accounting (USDT)

| Direction | Amount |
|---|---:|
| Borrowed (DODO flash loan) | 30,000.00 |
| Received — final GSS→USDT swap | 54,883.44 |
| Repaid — DODO flash loan | 30,000.00 |
| **Net profit (USDT retained)** | **+24,883.45** |

Confirmed by the trace log: `Attacker USDT balance after exploit:
24883.449810865059102747` ([2249](output.txt#L2249)).

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker contract"
    participant D as "DODO DPPOracle"
    participant R as "PancakeRouter"
    participant P0 as "GSS/USDT pair"
    participant P1 as "GSS/GSSDAO pair"
    participant T as "GSS token"

    Note over P0: reserve0 = 1,470,579 GSS<br/>USDT bal = 57,719

    A->>D: flashLoan(30,000 USDT)
    D-->>A: 30,000 USDT

    rect rgb(255,243,224)
    Note over A,T: Step 1 - buy GSS
    A->>R: swap 30,000 USDT -> GSS
    R->>P0: swap()
    P0-->>A: 725,246 GSS (after fees)
    Note over P0: bal 707,162 GSS == reserve0
    end

    rect rgb(232,245,233)
    Note over A,T: Step 2 - put extra GSS in pair0
    A->>T: transfer(pair0, 707,162 GSS)
    T->>T: processPair0 - 5% fee
    Note over P0: bal 1,379,966 GSS<br/>reserve0 stale 708,161 (surplus 671,804)
    end

    rect rgb(227,242,253)
    Note over A,T: Step 3 - one transfer runs twice
    A->>P0: skim(pair1)
    P0->>T: transfer(pair1, bal - reserve0 = 671,804 GSS)
    T->>P1: processPair0 moves 638,214 GSS
    T->>P1: processPair1 moves 638,214 GSS again
    Note over P0: bal 36,357 GSS
    Note over P1: GSS bal 2,104,798
    end

    rect rgb(243,229,245)
    Note over A,T: Step 4-5 - resync pair0, skim pair1 to self
    A->>P0: sync()
    Note over P0: reserve0 reset to 36,357 GSS
    A->>P1: skim(attacker)
    P1->>T: transfer(attacker, bal - reserve0 = 1,276,428 GSS)
    Note over A: now holds 1,232,737 GSS (+507,491)
    end

    rect rgb(255,235,238)
    Note over A,T: Step 6-7 - cash out and repay
    A->>R: swap 1,232,737 GSS -> USDT
    R->>P0: swap()
    P0-->>A: 54,883 USDT
    A->>D: repay 30,000 USDT
    end

    Note over A: Net +24,883 USDT
```

### Pool and balance changes

```mermaid
flowchart TD
    S0["Stage 0 - after buying GSS<br/>pair0: bal 707,162 GSS == reserve0<br/>USDT 57,719<br/>attacker holds 725,246 GSS"]
    S1["Stage 1 - after transfer(pair0)<br/>pair0: bal 1,379,966 GSS<br/>reserve0 stale 708,161<br/>surplus = 671,804 GSS"]
    S2["Stage 2 - after skim(pair0 -> pair1)<br/>pair1 GSS bal 2,104,798<br/>(638,214 GSS received twice)<br/>pair0: bal down to 36,357"]
    S3["Stage 3 - after sync(pair0)<br/>pair0 reserve0 reset to 36,357 GSS"]
    S4["Stage 4 - after skim(pair1 -> attacker)<br/>attacker holds 1,232,737 GSS<br/>(+507,491)"]
    S5["Stage 5 - after GSS->USDT dump<br/>attacker +54,883 USDT<br/>pair0 USDT drained to 1,755"]

    S0 -->|"transfer 707,162 GSS to pair0<br/>(5% fee)"| S1
    S1 -->|"skim to pair1:<br/>one transfer, run twice"| S2
    S2 -->|"sync pair0"| S3
    S3 -->|"skim pair1 to attacker"| S4
    S4 -->|"swap GSS -> USDT, repay loan"| S5

    style S2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S3 fill:#ffe0b2,stroke:#ef6c00,stroke-width:2px
    style S5 fill:#c8e6c9,stroke:#2e7d32
```

### The flaw inside `GSS._transfer`

```mermaid
flowchart TD
    In(["transfer(from = pair0, to = pair1, amount)"]) --> C0{"touches pair0?"}
    C0 -- "yes" --> P0["processPair0<br/>takes 5%, moves 95% to pair1"]
    C0 -- "no" --> C1
    P0 -->|"no else: keeps going"| C1{"touches pair1?"}
    C1 -- "yes" --> P1["processPair1<br/>takes 5%, moves 95% to pair1 AGAIN"]
    C1 -- "no" --> Done
    P1 --> Done(["pair0 lost the amount twice"])

    style P1 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Done fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Remediation

1. **Make the branches exclusive.** Use `else if`, or `return` after the first branch has moved the tokens.
2. **Move tokens in one place.** Let each branch only calculate its fees, and have `_transfer` do the final
   `super._transfer` once. Then a missing `else` can't move anything twice.
3. **Test every combination of special addresses.** With two pairs there are four cases: neither, only the first, only
   the second, and both. The last one was missed. Check that the sender always loses exactly `amount`.
4. **Remember that anyone can make a pair send tokens anywhere.** `skim(to)` makes the pair the sender and lets the
   caller pick the receiver. Excluding pairs from fees does not help here, because both branches still move the amount.

---

## Fix

**Process a transfer between the two GSS pairs only once.** In `GSS._transfer` the
`processPair1` branch becomes an `else if`. Nothing else changes: no storage layout change, no
interface change, no constructor change (the line count of the file is the same).

```diff
         if (from == uniswapV2Pair0 || to == uniswapV2Pair0) {
             processPair0(from, to, amount);
         }
-
-        if (from == uniswapV2Pair1 || to == uniswapV2Pair1) {
+        // A pair0 <-> pair1 transfer is processed once: each processPairX moves `amount` itself.
+        else if (from == uniswapV2Pair1 || to == uniswapV2Pair1) {
             processPair1(from, to, amount);
         }
```

**Why it stops the exploit.** `processPair0` and `processPair1` each end with a
`super._transfer(sender, recipient, amount)` of their own. A transfer from the GSS/USDT pair to
the GSS/GSSDAO pair matches both `if` blocks, so on the original token it was executed twice. In
the trace, the single `GSS.transfer(GSS_GSSDAO_POOL, 671,804 GSS)` made by
`GSS_USDT_POOL.skim(GSS_GSSDAO_POOL)` emits two `Transfer(GSS_USDT_POOL → GSS_GSSDAO_POOL, 638,214
GSS)` events ([output.txt:1902](output.txt#L1902) and [1942](output.txt#L1942)). That double move
is where the free GSS comes from: the GSS/USDT pair drops to 36,357 GSS, `sync()` writes that as
its reserve0 (making GSS about 19 times more expensive in USDT), and the GSS/GSSDAO pair holds a
1,276,428 GSS surplus that the second `skim` hands to the attacker. With the fix the transfer is
moved once: the GSS/USDT pair ends at exactly its 708,162 GSS reserve0, `sync()` changes nothing,
the second `skim` pays only the 638,214 GSS the GSSDAO pair really received, and selling the GSS
returns about 26,251 USDT. The attacker cannot repay the 30,000 USDT flash loan; the transaction
reverts with `BEP20: transfer amount exceeds balance` and the GSS/USDT pool keeps its 27,719.87
USDT.

**Provenance.** No post-mortem with a code fix and no fixed redeploy of GSS was found; the
DeFiHackLabs entry only tags the incident "skim token balance" and links the alert in the
reference below. The fix is derived from the trace above. The amount moved to the GSSDAO pair is exactly twice
the single transfer after fees (2 × 638,214 = 1,276,428 GSS), which identifies the double
execution as the cause. Excluding the pairs from fees would not remove it: `_tokenTransfer0` and
`_tokenTransfer1` both move the amount even when `takeFee` is false.

**Verified with Foundry.** The patched source ([patch/src/GSS.sol](patch/src/GSS.sol)) is
compiled with the on-chain contract's exact compiler settings, immutables carried over, and
etched over the live `GSS` token at the fork block
([patch/runtime/](patch/runtime/0x37e42b961ae37883bac2fc29207a5f88efa5db66.hex)).
[test/GSS_patch.sol](test/GSS_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2023-08-GSS_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsUsdtPool` (control, original code) | PASS: attacker gains 24,883.44 USDT; the GSS/USDT pool's USDT falls from 27,719.87 to 1,755.15 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `BEP20: transfer amount exceeds balance`; attacker gains nothing; the pool's USDT, GSS and reserves are unchanged |
| `test_patched_pairToPairTransferMovesAmountOnce` (pair-to-pair transfer) | PASS: `skim` of a 671,804.23 GSS surplus leaves the GSS/USDT pair at exactly its reserve0 (708,161.97 GSS) and credits the GSSDAO pair 638,214.02 GSS, the surplus minus the 5% fee, once |
| `test_patched_buyAndSellStillWork` (trading still works) | PASS: 1,000 USDT buys 48,526.66 GSS, selling it returns 900.16 USDT |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops in `GSS._transfer` as the skimmed
surplus is moved from the GSS/USDT pair to the GSS/GSSDAO pair: only the pair0 branch runs.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella
DeFiHackLabs repo has many unrelated PoCs that fail under `forge test`'s
whole-project build):

```bash
_shared/run_poc.sh 2023-08-GSS_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 31,108,558 is from
  Aug 2023). `foundry.toml` is configured with a BSC endpoint that serves
  historical state at that block; most pruned public RPCs will fail with
  `header not found` / `missing trie node`.
- Result: `[PASS] testExploit()` and
  `Attacker USDT balance after exploit: 24883.449810865059102747`.

Expected tail:

```
Ran 1 test for test/GSS_exp.sol:ContractTest
[PASS] testExploit() (gas: 2039268)
Logs:
  Attacker USDT balance after exploit: 24883.449810865059102747

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: DeFiHackLabs — GSS (BSC, ~$24.9K). SlowMist / Twitter
@bbbb analysis: https://twitter.com/bbbb/status/1694571228185723099*

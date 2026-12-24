# KEST (KEKESANTA) Exploit — A Transfer From the Pair to the Router Was Credited Twice

> **Vulnerability classes:** vuln/accounting/double-count · vuln/logic/incorrect-state-transition · vuln/logic/wrong-condition

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo does not whole-compile,
> so this PoC was extracted into a standalone project).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [KEKESANTA.sol](sources/KEKESANTA_7dda13/KEKESANTA.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$2.3K — **9.295 WBNB** drained from the KEST/WBNB PancakeSwap pair (attacker net profit **9.115 WBNB**, flash-loan premium 0.18 WBNB) |
| **Vulnerable contract** | `KEKESANTA` (KEST) — [`0x7dda132dd57b773a94E27c5CAA97834A73510429`](https://bscscan.com/address/0x7dda132dd57b773a94E27c5CAA97834A73510429#code) |
| **Victim pool** | KEST/WBNB PancakePair — [`0x2D9fFa7ea5D1aAabA58e60168517b49F57E7f85b`](https://bscscan.com/address/0x2D9fFa7ea5D1aAabA58e60168517b49F57E7f85b) |
| **Flash-loan source** | Radiant `LendingPool` — `0xd50Cf00b6e600Dd036Ba8eF475677d816d6c4281` (200 WBNB, 0.09% premium) |
| **Attacker EOA** | [`0x90c4c1aa895a086215765ec9639431309633b198`](https://bscscan.com/address/0x90c4c1aa895a086215765ec9639431309633b198) |
| **Attacker contract** | [`0xc25979956d6f6acfc3702c68dff7a4d871eee4aa`](https://bscscan.com/address/0xc25979956d6f6acfc3702c68dff7a4d871eee4aa) |
| **Attack tx** | [`0x2fcee04e64e54f3dd9c15db9ae44e4cbdd57ab4c6f01941a3acf470dc60bfc16`](https://app.blocksec.com/explorer/tx/bsc/0x2fcee04e64e54f3dd9c15db9ae44e4cbdd57ab4c6f01941a3acf470dc60bfc16) |
| **Chain / block / date** | BSC / 34,402,343 / December 16, 2023 |
| **Compiler** | Solidity v0.8.19, optimizer **off** (200 runs default, `OptimizationUsed = 0`) |
| **Bug class** | Double credit: two `if` blocks that both run for the same transfer create tokens out of nothing |

---

## TL;DR

KEST takes a fee of 2% when somebody buys or sells. The code has one `if` block for "the sender is a market" (a purchase)
and one for "the receiver is a market" (a sale). Both the trading pair and the PancakeSwap router count as a market. **So if the pair
sends KEST to the router, both blocks run, and the router gets the tokens twice.** The sender pays only once. The attacker used this
nine times, got more and more free KEST, and sold them for the pool's WBNB.

1. The attacker borrows 200 WBNB with a flash loan.
2. They buy 334.9 billion KEST with the **router as the receiver**. The router gets **656.4 billion**
   ([output.txt:270](output.txt), [output.txt:338](output.txt)).
3. They remove a tiny bit of liquidity with a router function that sends **all KEST of the router** to them.
4. They sell these KEST and get more WBNB than they had paid.
5. After nine rounds the pool has 0.166 of its 9.461 WBNB left. The attacker repays the loan and keeps **9.115 WBNB**.

---

## Background — what KEST does

KEST is a token on BSC with a pool on PancakeSwap (KEST/WBNB). For each trade, 2% go to a marketing wallet. To know what a trade is,
the token looks at both addresses of a transfer:

```solidity
function isMarket(address user) internal view returns(bool){
    if (user == address(_router) || user == address(_pair)){ return true; }
    ...
```
([KEKESANTA.sol:1151-1155](sources/KEKESANTA_7dda13/KEKESANTA.sol#L1151-L1155))

Normally one side is a market and the other side is a user. But the router offers functions in which the pair sends tokens to
the router first, for example when somebody removes liquidity.

---

## The vulnerable code

```solidity
if (isMarket(from)){
    uint fee = takeAFee(amount, buyFee);
    _balances[from] = fromBalance - amount;
    _balances[to] += amount - fee;              // first credit
    _balances[marketWallet] += fee;
}
if (isMarket(to)){                              // ⚠️ should be "else if"
    uint fee = takeAFee(amount, sellFee);
    _balances[from] = fromBalance - amount;     // the same number again, so the sender pays once
    _balances[to] += amount - fee;              // ⚠️ second credit
    _balances[marketWallet] += fee;
}
```
([KEKESANTA.sol:969-991](sources/KEKESANTA_7dda13/KEKESANTA.sol#L969-L991))

---

## Root cause — why it was possible

**Two conditions that the developer thought of as "either, or" can both be true.** The line for the sender *writes* a value, so doing
it twice changes nothing. The line for the receiver *adds* a value, so doing it twice doubles the credit.

| Transfer of 100 KEST | Sender | Receiver | Marketing | New KEST |
|---|---:|---:|---:|---:|
| Pair → user (purchase) | −100 | +98 | +2 | 0 |
| User → pair (sale) | −100 | +98 | +2 | 0 |
| **Pair → router** | −100 | **+196** | +4 | **+100** |

At the end, the pair alone holds 29.6 trillion KEST. The official total supply is 1 trillion.

### What is not the cause

- **The fee of 2% and `skim()`.** An older version of this page said that the fee makes the pair's reserves wrong and that
  `skim()` uses this. In fact this part of each round **costs** the attacker money: they buy KEST for about 200 WBNB and
  sell them again. It only makes KEST expensive for a moment and brings the pair into the right state.
- **The router.** It did what it always does: it sends its whole balance to the user after removing liquidity.
- **The flash loan.** It only gives the 200 WBNB.

---

## Preconditions

- The pair and the router are both markets, and neither is free of fees.
- A public function lets the pair send KEST to the router. `swapTokensForExactTokens(..., to = router)` does this.
- A second function brings the router's balance to the attacker: `removeLiquidityETHSupportingFeeOnTransferTokens()`. For
  this, the attacker needs a few LP tokens and creates them at the start.
- The pool has WBNB.

---

## Attack walkthrough (with on-chain numbers from the trace)

KEST in billions.

| # | Step | Result | Trace |
|---|---|---|---|
| 1 | Flash loan of 200 WBNB from Radiant | +200 WBNB | — |
| 2 | Buy a few KEST for 0.01 WBNB and add them to the pool as liquidity | a few LP tokens | [output.txt:59-137](output.txt) |
| 3 | Round 1: buy KEST with all WBNB; send them to the pair; `skim()`; sell them with a direct `swap()` | 199.98 WBNB out, 199.37 WBNB back | [output.txt:148-243](output.txt) |
| 4 | **Buy 334.9 KEST, receiver = router** | costs 29.3 WBNB; **the router gets 656.4** | [output.txt:250-280](output.txt) |
| 5 | Remove a tiny bit of liquidity | the router sends all its KEST to the attacker: 643.2 after the fee | [output.txt:286-347](output.txt) |
| 6 | Sell them | +33.3 WBNB | [output.txt:365-394](output.txt) |
| 7 | Rounds 2 to 9 | the same, with larger amounts each time | from [output.txt:404](output.txt) |
| 8 | Repay the flash loan | −200.18 WBNB | — |

The attacker's WBNB grows with every round: 199.98, 203.34, 205.53, 206.95, 207.86, 208.44 and so on.

| Pool | Before | After ([output.txt:2426](output.txt)) |
|---|---:|---:|
| WBNB | 9.461 | **0.166** |
| KEST | 477 billion | 29,552 billion |

### Profit / loss accounting (WBNB)

| Item | Amount (WBNB) |
|---|---:|
| Flash loan received | 200.000 |
| Flash loan repaid, with the fee of 0.09% | −200.180 |
| **Net attacker profit** | **+9.115** |
| Taken from the pool (9.461 → 0.166) | 9.295 = 9.115 + 0.180 |

---

## Diagrams

### One round of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant P as KEST/WBNB pair
    participant K as KEST token
    participant R as Router

    A->>P: buy 334.9 billion KEST, receiver = router
    P->>K: transfer 334.9 billion to the router
    rect rgb(255,235,238)
    K->>R: +328.2 billion (sender is a market)
    K->>R: +328.2 billion (receiver is a market)
    end
    A->>R: remove a tiny bit of liquidity
    R-->>A: all its KEST, 656.4 billion before the fee
    A->>P: sell them
    P-->>A: more WBNB than the attacker paid
```

### The two conditions

```mermaid
flowchart TD
    T["Transfer: pair to router"] --> A{"Sender is<br/>a market?"}
    A -- "Yes" --> C1["Credit the receiver"]
    C1 --> B{"Receiver is<br/>a market?"}
    B -- "Yes" --> C2["Credit the receiver AGAIN"]
    C1 -. "with else if" .-> E["Finished: one credit"]

    style C1 fill:#e3f2fd,stroke:#1565c0
    style C2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style E fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Use `else if`**, so that only one of the two blocks can run. See the Fix section.
2. **Move the tokens only once, at one place.** First calculate the fee, then write the balances: sender minus the amount,
   receiver plus the amount without the fee, wallet plus the fee.
3. **Test that a transfer never changes the sum of all balances**, for every pair of addresses: user, pair, router and the
   token itself. This test finds the bug at once.
4. **Don't treat the router as a market.** The pair is enough to recognize a trade.

---

## Fix

**Tax a transfer between two market addresses once, not twice.** In `_transfer()` the sell-fee
branch becomes `else if (isMarket(to))`, so it runs only when the buy-fee branch did not. A
transfer from the pair to the router is now debited once and credited once. Ordinary buys and
sells are unchanged (2% to `marketWallet`), and so are the storage layout, the interface and the
fee rates.

```diff
             if (isMarket(from)){
                 uint fee = takeAFee(amount, buyFee);
                 _balances[from] = fromBalance - amount;
                 _balances[to] += amount - fee;
                 _balances[marketWallet] += fee;
             }
-            if (isMarket(to)){
+            else if (isMarket(to)){
                 uint fee = takeAFee(amount, sellFee);
                 _balances[from] = fromBalance - amount;
                 _balances[to] += amount - fee;
                 _balances[marketWallet] += fee;
             }
```

**Why it stops the exploit.** `isMarket()` is true for both the pair and the router, so on the
original code a pair → router transfer ran both branches: the pair was debited `amount` once
(the second branch rewrites the same `fromBalance - amount`), but the router was credited
`amount - 2%` twice. Each pass of the attack loop has KEST sent from the pair to the router
(`swapTokensForExactTokens(..., to = router)` and `removeLiquidityETHSupportingFeeOnTransferTokens`),
then collects the router's whole, doubled balance and sells it into the pool. With the fix the
router holds only the KEST the pair really paid out: for a 1 WBNB buy routed to the router, the
pair pays out 45,523,055,151.6 KEST and the router is credited 44,612,594,048.6 KEST (patched)
instead of 89,225,188,097.2 KEST (original). Without the minted KEST the same nine passes turn
200 WBNB into 184.50 WBNB, so Radiant's pull of the 200.18 WBNB repayment fails and the whole
transaction reverts with `SafeERC20: low-level call failed`. The pool keeps its 9.461 WBNB and
its reserves.

**Provenance.** MetaSec's incident analysis
([X thread](https://x.com/MetaSec_xyz/status/1736077719849623718)) names the cause: the router's
balance is added twice when KEST is transferred from the pair to the router. No KEST fix commit,
patched redeploy or project post-mortem was found; the code change that removes that cause is
ours. The double credit is what creates KEST out of nothing: the pair's KEST reserve ends the attack at 2.96e31 wei, about 30 times the
1e30 total supply. Excluding the pair from fees would also remove it,
because excluded transfers take a single code path; the patch keeps the taxes and fixes the
double branch directly. A separate bug (a transfer between two non-market,
non-excluded addresses moves no balance) is left as it is: the attack does not use it.

**Verified with Foundry.** The patched source
([patch/src/KEKESANTA.sol](patch/src/KEKESANTA.sol)) is compiled with the on-chain contract's
exact compiler settings and etched over the live KEST token at the fork block
([patch/runtime/](patch/runtime/0x7dda132dd57b773a94e27c5caa97834a73510429.hex)).
[test/KEST_patch.sol](test/KEST_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2023-12-KEST_exp --match-path test/KEST_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPool` (control, original code) | PASS: attacker profit 9.115077346949637803 WBNB; pool WBNB 9.461 → 0.166 |
| `test_vulnerable_pairToRouterCreditedTwice` (control, original code) | PASS: 45,523,055,151.6 KEST leave the pair, the router is credited 89,225,188,097.2 KEST |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `SafeERC20: low-level call failed`; attacker profit 0; pool WBNB and both reserves unchanged |
| `test_patched_loopLosesMoney` (same 9 passes, no flash loan) | PASS: 200 WBNB in, 184.496794579556287420 WBNB out (< 200.18 owed) |
| `test_patched_pairToRouterCreditedOnce` (the fixed transfer) | PASS: router credited 44,612,594,048.6 KEST (amount − 2%), pair + router + `marketWallet` KEST conserved |
| `test_patched_buyAndSellTaxedOnce` (honest trading) | PASS: a router buy and sell each credit `amount − 2%` and send 2% to `marketWallet` once |

The two pair → router tests first make the pair a moderator of KEST's anti-bot `Controller` (an
owner call): its sell check is unrelated to the fix and otherwise blocks a fresh pair → router
transfer on both versions.

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `_transfer()`. "Go to the fix" stops on the first pair → router
transfer of the loop, where the router is now credited once.

---

## How to reproduce

```bash
_shared/run_poc.sh 2023-12-KEST_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 34,402,343, Dec 2023). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block; pruned
  public RPCs fail with `historical state ... is not available` / `header not found`.
- Result: `[PASS] testExploit()` — attacker ends with **9.115077346949637803 WBNB** starting from 0.

Expected tail:

```
Ran 1 test for test/KEST_exp.sol:KESTExploit
[PASS] testExploit() (gas: 3702580)
  Exploiter WBNB balance before attack: 0.000000000000000000
  Exploiter WBNB balance after attack: 9.115077346949637803
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: post-mortem thread — https://x.com/MetaSec_xyz/status/1736077719849623718 (KEST/KEKESANTA, BSC, ~$2.3K).*

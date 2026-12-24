# MAMO (Matmo) Exploit — Locked Tokens Count as Balance, So the Pair Accepts a Payment It Can Never Spend

> **Vulnerability classes:** vuln/logic/incorrect-accounting · vuln/defi/pair-reserve-desync

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo does not whole-compile,
> so this PoC was extracted into a standalone project).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [sources/MAMO_4341bd/MAMO.sol](sources/MAMO_4341bd/MAMO.sol).

---

## Key info

| | |
|---|---|
| **Loss** | The MAMO/USDT pair lost **5,683.06 USDT**. The attacker made **5.7958 WBNB**, including about 26.5 USDT that they already had |
| **Vulnerable contract (token)** | `MAMO` (Matmo) — [`0x4341bdCEd3908A45835C67A2DbBDe2d2dAA6645D`](https://bscscan.com/address/0x4341bdCEd3908A45835C67A2DbBDe2d2dAA6645D#code) |
| **Helper contract (unverified)** | `BuyToken` helper — [`0xa915Bb6D5C117fB95E9ac2edDaE68AAd5EdB5841`](https://bscscan.com/address/0xa915Bb6D5C117fB95E9ac2edDaE68AAd5EdB5841), which may add locked tokens to any account |
| **Victim pool** | MAMO/USDT PancakePair — [`0x5813d7818c9d8F29A9a96B00031ef576E892DEf4`](https://bscscan.com/address/0x5813d7818c9d8F29A9a96B00031ef576E892DEf4). The pair works correctly; the flaw is in the token |
| **Flash-loan source** | DODO DVM (WBNB/quote) — `0xD534fAE679f7F02364D177E9D44F1D15963c0Dd7` |
| **Attacker EOA** | [`0x829fe73463ceae6579973b8bcd1e018976040ec4`](https://bscscan.com/address/0x829fe73463ceae6579973b8bcd1e018976040ec4) |
| **Attacker contract** | [`0xd7a7d90b63da1b4e7ef79cb36935d38af0d6d0b4`](https://bscscan.com/address/0xd7a7d90b63da1b4e7ef79cb36935d38af0d6d0b4) |
| **Attack tx** | [`0x189a8dc1e0fea34fd7f5fa78c6e9bdf099a8d575ff5c557fa30d90c6acd0b29f`](https://bscscan.com/tx/0x189a8dc1e0fea34fd7f5fa78c6e9bdf099a8d575ff5c557fa30d90c6acd0b29f) |
| **Chain / block / date** | BSC / 34,083,189 / Dec 5, 2023 |
| **Compiler** | Solidity v0.8.18, optimizer disabled (200 runs) |
| **Bug class** | Wrong accounting: `balanceOf` includes locked tokens that `transfer` can't move |

---

## TL;DR

MAMO could give an account locked tokens, which the owner can't move until they are unlocked. But `balanceOf` counted them like normal tokens. The project's own sale contract gave 9,500,000 locked tokens to the MAMO/USDT pair. The pair saw a bigger balance, took it as a payment, and paid real USDT for it. Nobody had sent any MAMO.

1. The attacker borrows **19 WBNB**, unwraps it and calls `BuyToken` with 19 BNB ([output.txt:1598](output.txt)).
2. The sale contract gives **95,000,000 locked MAMO** to the attacker and **9,500,000 locked MAMO** to the pair
   ([output.txt:1599](output.txt), [output.txt:1605](output.txt)).
3. The attacker calls `swap` on the pair without sending any tokens. The pair asks for its MAMO balance and gets
   40,003,694, which is 9,500,000 more than it recorded ([output.txt:1625-1626](output.txt)). It pays out
   **5,683.06 USDT**.
4. The attacker swaps the USDT to **24.7958 WBNB**, repays 19 and keeps **5.7958 WBNB**
   ([output.txt:1690](output.txt)).

The attacker's own 95,000,000 MAMO are worth nothing. They are locked too.

---

## Background — what MAMO does

MAMO keeps two kinds of tokens for each account:

- **normal tokens**, in `_balances`;
- **locked tokens**, in the "treasury". The project can give them to anyone. They become spendable over time, after the
  project sets a start and an end date with `setTime()`.

`giveawayOne(account, amount, times)` adds locked tokens. Only approved addresses may call it. One of them is a sale
contract with a public function `BuyToken(pair)`: the buyer pays BNB and receives locked MAMO, and the pair receives some
too.

A PancakeSwap pair checks payments by comparing its token balance with the balance it recorded last time. The
difference is what the user paid. So the pair fully trusts the token's `balanceOf`.

| Item | Value | Source |
|---|---:|---|
| MAMO recorded by the pair | 30,503,694 | [output.txt:1615](output.txt) |
| USDT in the pair | 23,976.63 | [output.txt:1615](output.txt) |

---

## The vulnerable code

### 1. `balanceOf` includes locked tokens

```solidity
function balanceOf(address account) public view returns (uint256) {
    return _balances[account] + getTreasury(account);   // ⚠️ all locked tokens, spendable or not
}
```
([MAMO.sol:438-440](sources/MAMO_4341bd/MAMO.sol#L438-L440))

### 2. `transfer` can't move them

```solidity
function count(T storage t) internal view returns (uint) {
    uint amount = 0;
    uint ts = block.timestamp;
    if (
        t.start > 0 && t.end > t.start && t.fund > t.reward && ts > t.start   // needs dates
    ) {
        ...
    }
    return amount;                                      // no dates set: 0 can be spent
}
```
([MAMO.sol:12-31](sources/MAMO_4341bd/MAMO.sol#L12-L31))

`_safeTransfer` first uses normal tokens, then whatever `count()` allows, and otherwise reverts with
`Failed: Invalid balance` ([MAMO.sol:281-305](sources/MAMO_4341bd/MAMO.sol#L281-L305)). New locked tokens have no dates, so `count()` is 0.

So one function says "you have 9,500,000 more tokens" and the other says "you can't move any of them".

---

## Root cause — why it was possible

**`balanceOf` promises tokens that `transfer` can't deliver.** Every contract that uses MAMO expects these two functions
to agree. The pair is one of them. It was paid 5,683.06 USDT worth of tokens that it can never send to anyone.

### What about `BuyToken`

Anyone could call it, and it gave locked tokens to the pair. This made the attack possible. But the function isn't free:
the attacker paid 19 BNB, which went to another address ([output.txt:1611](output.txt)). And giving locked tokens to a
pair would do no harm if `balanceOf` reported only spendable tokens. Our test shows this: with only `balanceOf` changed,
`BuyToken` still works and the swap reverts.

---

## Preconditions

- The sale contract is approved to give out locked tokens, and anyone can call it.
- The USDT in the pair is worth more than the BNB that `BuyToken` costs.
- 19 BNB for one transaction. A flash loan provides it.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount | Trace |
|---|---|---:|---|
| 1 | Flash loan from DODO, then unwrap | 19 WBNB | [output.txt:1582-1597](output.txt) |
| 2 | Call `BuyToken(pair)` with 19 BNB | −19 BNB | [output.txt:1598](output.txt) |
| 3 | Locked tokens for the attacker | 95,000,000 MAMO | [output.txt:1599](output.txt) |
| 4 | Locked tokens for the pair | 9,500,000 MAMO | [output.txt:1605](output.txt) |
| 5 | Ask the router for the price of 9,500,000 MAMO | 5,683.06 USDT | [output.txt:1616-1617](output.txt) |
| 6 | Call `pair.swap()` without sending MAMO | +5,683.06 USDT | [output.txt:1618-1624](output.txt) |
| 7 | The pair reads its balance: 40,003,694 instead of 30,503,694 | accepted as payment | [output.txt:1625-1630](output.txt) |
| 8 | Swap all USDT to WBNB | +24.7958 WBNB | [output.txt:1643-1656](output.txt) |
| 9 | Repay DODO | −19 WBNB | [output.txt:1671](output.txt) |
| 10 | **Profit** | **5.7958 WBNB** | [output.txt:1690](output.txt) |

In step 8 the attacker sells 5,709.57 USDT. About 26.51 USDT of it was already in the attacker's contract. Without it
the profit is 5.6807 WBNB.

The pair's USDT falls from 23,976.63 to 18,293.56 ([output.txt:1628](output.txt)).

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant B as Sale contract
    participant M as MAMO token
    participant P as MAMO/USDT pair

    A->>B: BuyToken(pair), pays 19 BNB
    B->>M: 95,000,000 locked MAMO for the attacker
    B->>M: 9,500,000 locked MAMO for the pair
    A->>P: swap, asks for 5,683 USDT
    Note over A,P: no MAMO is sent
    P-->>A: 5,683 USDT
    rect rgb(255,235,238)
    P->>M: balanceOf(pair)?
    M-->>P: 40,003,694
    Note over P: recorded 30,503,694<br/>so 9,500,000 was paid
    end
```

### Two functions that disagree

```mermaid
flowchart TD
    L["9,500,000 locked MAMO<br/>no unlock dates set"] --> B["balanceOf<br/>counts all of it"]
    L --> T["transfer<br/>can use 0 of it"]
    B --> P["the pair thinks it was paid<br/>and sends 5,683 USDT"]
    T --> S["the pair can never<br/>send these tokens to anyone"]

    style B fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style P fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style S fill:#fff3e0,stroke:#ef6c00
```

---

## Remediation

1. **`balanceOf` must return only what the account can transfer now.** Show locked tokens in a separate function, such as
   `lockedBalanceOf`.
2. **Never change a pair's balance without a transfer.** A pair treats every increase as a payment.
3. **Limit what an approved helper can do.** A public sale contract should not be able to give tokens to any address that
   the caller names.
4. **Test that the two agree.** For every account, transferring the full `balanceOf` must succeed.

---

## Fix

**Count only spendable treasury credits in balanceOf.** `balanceOf()` now adds the vested,
not-yet-claimed part of each treasury bucket (`Treasury.count()`, the same amount `transfer()`
can settle) instead of the raw `fund - reward`. That is the only change: `getTreasury()` (still
used by `swapTeasury()` and `info()`), `giveaway()` / `giveawayOne()`, the storage layout and the
interface stay as they were.

```diff
     function balanceOf(address account) public view returns (uint256) {
-        return _balances[account] + getTreasury(account);
+        return _balances[account] + _treasury[ANCHOR][account].count() + _treasury[BANK][account].count();
     }
```

**Why it stops the exploit.** The attacker never sends MAMO to the pair. `BuyToken` makes
`giveawayOne(pair, 9.5M, 1)` credit the pair's `ANCHOR` treasury bucket, and the original
`balanceOf(pair)` counted that credit, so `PancakePair.swap()` saw 40,003,694 MAMO against a
30,503,694 reserve and treated 9.5M MAMO as paid in. That credit has no vesting window
(`start == end == 0`), so `Treasury.count()` is 0 and `_safeTransfer()` could never move it: the
pair was paid in tokens it cannot spend. With the fix, `balanceOf(pair)` stays at the reserve,
`amount0In` is 0 and `swap()` reverts with `Pancake: INSUFFICIENT_INPUT_AMOUNT`. The flash loan
unwinds and the pair keeps its 23,976.63 USDT. `BuyToken` itself still runs; the 95M MAMO it
credits to the caller is vesting-locked either way.

**Provenance.** Derived: no post-mortem, fix commit or fixed redeploy of MAMO was found, and the
`BuyToken` helper (`0xa915Bb…`) is unverified, so its logic cannot be patched. The fix removes the
token-side cause and is remediation item 1 above (changing `getTreasury()` instead would also
change `swapTeasury()`). The
95,000,000 MAMO credited to the attacker is **not** spendable. `balanceOf` reports it, but
`transfer` reverts with `Failed: Invalid balance` because `Treasury.count()` is 0 until `setTime()`
opens a vesting window (`test_vulnerable_unvestedCreditNotSpendable` shows this on the original
code). The profit comes only from the 9.5M credit to the pair.

**Verified with Foundry.** The patched source ([patch/src/MAMO.sol](patch/src/MAMO.sol)) is
compiled with the on-chain contract's exact compiler settings (the builder reproduces the
deployed bytecode first) and etched over the live token at the fork block
([patch/runtime/](patch/runtime/0x4341bdced3908a45835c67a2dbbde2d2daa6645d.hex)).
[test/MAMO_patch.sol](test/MAMO_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2023-12-MAMO_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: the pair loses 5,683.06 USDT; a fresh attacker contract nets 5.6807 WBNB (the original also held ~26.5 USDT of dust, hence 5.7958) |
| `test_vulnerable_unvestedCreditNotSpendable` (control, original code) | PASS: an unvested `giveawayOne` credit shows in `balanceOf` but `transfer` reverts with `Failed: Invalid balance` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `Pancake: INSUFFICIENT_INPUT_AMOUNT`; the pair keeps 23,976.63 USDT, reserves unchanged, attacker gains nothing |
| `test_patched_honestSwapsStillWork` (functionality) | PASS: 100 USDT buys 126,378.80 MAMO, selling it back returns 99.50 USDT |
| `test_patched_vestedCreditIsSpendable` (functionality) | PASS: after `setTime(alice, 100)`, `balanceOf` shows 500 of 1,000 MAMO at mid-vesting, alice can transfer exactly that, and the rest at the end |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" stops at the `balanceOf(pair)` call inside
`swap()`, which now returns the 30.5M reserve instead of 40M.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has several
unrelated PoCs that fail to compile under a whole-project `forge test` build):

```bash
_shared/run_poc.sh 2023-12-MAMO_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 34,083,188). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block; most public
  BSC RPCs prune it and fail with `header not found` / `missing trie node`.
- Result: `[PASS] testExploit()` — attacker ends with **5.7958 WBNB** and **95,000,000 MAMO**.

Expected tail:

```
Ran 1 test for test/MAMO_exp.sol:ContractTest
[PASS] testExploit() (gas: 348161)
  [Begin] Attacker WBNB before exploit: 0.000000000000000000
  [Begin] Attacker MAMO before exploit: 0
  [End] Attacker WBNB after exploit: 5.795775424049180160
  [End] Attacker MAMO after exploit: 95000000000000000000000000
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: DeFiHackLabs — MAMO (Matmo), BSC, ~$3.3K. Attack tx
`0x189a8dc1e0fea34fd7f5fa78c6e9bdf099a8d575ff5c557fa30d90c6acd0b29f`.*

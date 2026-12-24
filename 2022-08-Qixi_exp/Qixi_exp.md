# QIXI Token Exploit — Fee Transfer Underflows an Empty Balance → Free Tokens Repay a Flash Swap

> **Vulnerability classes:** vuln/arithmetic/underflow

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains several unrelated
> PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [Token.sol](sources/Token_65F11B/Token.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~**6.895 WBNB** (≈ the entire WBNB reserve of the QIXI/WBNB pair) |
| **Vulnerable contract** | `QIXI` token — [`0x65F11B2de17c4af7A8f70858D6CcB63AAC215697`](https://bscscan.com/address/0x65F11B2de17c4af7A8f70858D6CcB63AAC215697#code) |
| **Victim pool** | QIXI/WBNB PancakePair — [`0x88fF4f62A75733C0f5afe58672121568a680DE84`](https://bscscan.com/address/0x88fF4f62A75733C0f5afe58672121568a680DE84) |
| **Attacker EOA** | [`0x2723e1f6a9a3cd003fd395cc46882e4573cb249f`](https://bscscan.com/address/0x2723e1f6a9a3cd003fd395cc46882e4573cb249f) |
| **Attacker contract** | [`0xb7b0fe129fefa222efd4eb1f6bef9de339339bbb`](https://bscscan.com/address/0xb7b0fe129fefa222efd4eb1f6bef9de339339bbb) |
| **Attack tx** | [`0x16be4fe1c8fcab578fcb999cbc40885ba0d4ba9f3782a67bd215fb56dc579062`](https://app.blocksec.com/explorer/tx/bsc/0x16be4fe1c8fcab578fcb999cbc40885ba0d4ba9f3782a67bd215fb56dc579062) |
| **Chain / block / date** | BSC / fork at block **20,120,884** / August 2022 |
| **Compiler** | Token: `v0.4.25+commit.59dbf8f1` (optimizer, 200 runs); Pair: `v0.5.16` |
| **Bug class** | Unchecked subtraction: `_basicTransfer` lets a sender with 0 tokens go below zero and wrap round to about 2^256 |

---

## TL;DR

QIXI let an address with no tokens send as many as it liked. Its fee code subtracted from the sender's balance without checking that the balance was large enough, so an empty balance wrapped round to a gigantic number. The attacker used tokens created this way to pay for all 6.9 WBNB in the QIXI/WBNB pool.

1. The attacker calls `swap()` on the pair and asks for almost all of its WBNB. A Uniswap V2 pair sends the
   tokens first and asks for payment afterwards, in a callback:

   ```solidity
   Pair.swap(0, WBNB.balanceOf(Pair) - 1e7, attacker, data);   // take almost all the WBNB
   // inside the pancakeCall callback:
   qixi.transfer(Pair, 999_999_999_999_999e18);                 // pay with QIXI the attacker does not have
   ```

2. The attacker holds **0 QIXI**, so this transfer should fail. But before QIXI debits the full amount, it sends
   a small fee to ten random addresses with
   [`_basicTransfer`](sources/Token_65F11B/Token.sol#L163-L169), which has no balance check. The first fee takes
   the attacker's balance below zero, and it wraps to about 2^256.
3. The main debit does check the balance. By then the balance is enormous, so the check passes.
4. The pair receives about 980 trillion QIXI. It held 646.62 QIXI before, so its own `k` check is satisfied and
   the swap completes.

The attacker keeps **6.895371397404556949 WBNB**. The pair is left with worthless QIXI and `1e7` wei of WBNB.

---

## Background — what QIXI is

`QIXI` ([source](sources/Token_65F11B/Token.sol)) is a Solidity **0.4.25** "tax token" on BSC. Two facts matter:

1. **Arithmetic is not checked by default.** Solidity started to revert on overflow and underflow in version 0.8.
   In 0.4.25, `0 - 1` gives the largest `uint256`. Contracts of that time used the SafeMath library to add the
   check, and QIXI does so almost everywhere. `_basicTransfer` is the exception.

2. **Every normal transfer pays a fee first.** `_transfer`
   ([:102-143](sources/Token_65F11B/Token.sol#L102-L143)) takes `value / 10000` from the sender and spreads it
   over ten pseudo-random addresses. Only then does it debit the rest. It also burns 2%, so the receiver gets a
   little less than was sent.

The token has an owner-only mint function, `mmm`. It plays no part in this attack: the attacker was not the owner
and did not call it.

The QIXI/WBNB pair at the fork block held:

| Reserve | Amount |
|---|---|
| QIXI (`reserve0`) | **646.6233663289966 QIXI** |
| WBNB (`reserve1`) | **6.895371397414556949 WBNB** ← the prize |

(Decoded from the pair's packed reserve slot in [output.txt:66](output.txt).)

---

## The vulnerable code

### 1. The fee helper subtracts without a check (the bug)

```solidity
function _basicTransfer(address sender, address recipient, uint256 value) internal returns (bool) {
    balanceOf[sender] -= value;       // ⚠️ no check: 0 - value wraps to about 2^256
    balanceOf[recipient] += value;
    emit Transfer(sender, recipient, value);
    return true;
}
```

[Token.sol:163-169](sources/Token_65F11B/Token.sol#L163-L169)

### 2. The helper runs before the checked debit

```solidity
function _transfer(address from, address to, uint value) internal {
    require(to != address(0), "is 0 address");
    require(!_lkck[from], "is lkck");

    if(!_isExcludedFromfew[from] && !_isExcludedFromfew[to]){
        address ad;
        uint256 freeToken = value/10000;                 // 0.01% fee...
        for(int i=0;i <=9;i++){
            ad = address(uint160(uint(keccak256(abi.encodePacked(i, value, block.timestamp)))));
            _basicTransfer(from, ad, freeToken/10);      // ⚠️ ...taken with no balance check
        }
        value -= freeToken;
    }
    // ...
    balanceOf[from] = balanceOf[from].sub(value);        // SafeMath, but the balance is already huge
    balanceOf[to]   = balanceOf[to].add(value).sub(few).sub(burn);
    // ...
}
```

[Token.sol:102-143](sources/Token_65F11B/Token.sol#L102-L143) (shortened)

The trace shows both steps in one storage change. The attacker's QIXI balance goes from `0` to
`0xffff…ceb239bb726cd51f5ba9a7640000` ([output.txt:50](output.txt)), which is about 1.158 × 10⁵⁹ QIXI. That is the
balance left **after** paying the pair.

### 3. The pair only checks `k`

The pair's `swap()` ([PancakePair.sol](sources/PancakePair_88fF4f/PancakePair.sol)) sends the WBNB, calls
`pancakeCall` on the receiver, then reads its own balances and requires
`balance0Adjusted · balance1Adjusted ≥ reserve0 · reserve1`. It works as designed. It relies on the token to refuse
a transfer that the sender cannot afford.

---

## Root cause — why it was possible

**`_basicTransfer` lets a sender spend more than they have.** It uses `-=` in Solidity 0.4.25, which wraps
instead of failing.

SafeMath protects the main debit, but it runs too late. The fee step runs first and has already turned the empty
balance into a huge one:

| Step in `transfer(pair, 10¹⁵ QIXI)` | Attacker's QIXI balance |
|---|---|
| Before | 0 |
| First of ten fee payments, 10¹⁰ QIXI (approx.), unchecked | wraps to about 1.158 × 10⁵⁹ |
| Nine more fee payments | still about 1.158 × 10⁵⁹ |
| Main debit with SafeMath | check passes |

Anyone could do this with any amount large enough for the fee to be above zero. So QIXI had, in effect, an
unlimited free supply, and any pool that held it could be emptied.

The flash swap is a convenience. It put the theft in one transaction with no starting money, but the attacker
could also have sent the free QIXI to the pair first and then swapped.

---

## Preconditions

- A QIXI/WBNB pair exists holding real WBNB (here **6.8954 WBNB**) against a small QIXI reserve
  (**646.62 QIXI**).
- The attacker is a normal address: not excluded from fees, so the unchecked fee step runs, and not blocked
  (`_lkck[attacker] == false`).
- The attacker needs **no QIXI**. A balance of 0 is what makes the first subtraction wrap.

No flash loan and no working capital are required: the WBNB is taken *first* via the flash-swap, and
the repayment is in QIXI that the bug creates.

---

## Attack walkthrough (with on-chain numbers from the trace)

The pair's `token0 = QIXI` (`reserve0`), `token1 = WBNB` (`reserve1`). All figures are taken directly
from [output.txt](output.txt).

| # | Step | Call / event | QIXI side | WBNB side |
|---|------|------|----------:|----------:|
| 0 | **Initial reserves** | decoded from packed slot, [output.txt:66](output.txt) | 646.6233663289966 QIXI | 6.895371397414556949 WBNB |
| 1 | Read pair WBNB balance | `WBNB.balanceOf(Pair)` → `6.895371397414556949` ([output.txt:20](output.txt)) | — | — |
| 2 | **Flash-swap out** | `Pair.swap(0, 6.895371397404556949e18, attacker, "0x123")` ([output.txt:21](output.txt)); pair `transfer`s the WBNB to attacker *before* repayment ([output.txt:22-23](output.txt)) | 646.62 QIXI | **leaves only 1e7 wei** in pair |
| 3 | **Callback pays with QIXI it doesn't have** | `pancakeCall` → `qixi.transfer(Pair, 999_999_999_999_999e18)` ([test/Qixi_exp.sol:28-30](test/Qixi_exp.sol#L28-L30), [output.txt:29](output.txt)) | scatter 10×`9.99999999e27` to random addrs ([output.txt:30-39](output.txt)); burn `1.9998e31` to dEaD ([output.txt:40](output.txt)); attacker's balance wraps from 0 ([output.txt:50](output.txt)); pair credited **9.799e14 QIXI** ([output.txt:41,59](output.txt)) | — |
| 4 | **`k` re-check passes** | pair reads `balanceOf(QIXI)=9.799e32`, `balanceOf(WBNB)=1e7` ([output.txt:58-61](output.txt)); `Sync` / `Swap` emitted ([output.txt:62-63](output.txt)) | reserve0 = **979,902,000,000,645.6 QIXI** | reserve1 = **1e7 wei WBNB** |
| 5 | **Attacker holds the WBNB** | `WBNB.balanceOf(attacker) = 6.895371397404556949` ([output.txt:69-71](output.txt)) | — | attacker walks off with **6.8954 WBNB** |

**`k` arithmetic** (verified):

```
k_before = 646.62 QIXI (646623366328996596407 wei) × 6.8954 WBNB (6895371397414556949 wei)
         = 4.4587e39
k_after  = 9.799e14 QIXI (979902000000645643464328996596407 wei) × 1e7 wei WBNB
         = 9.7990e39
k_after / k_before ≈ 2.20   →  invariant satisfied (≥ 1), swap allowed.
```

The `Swap` event records `amount0In = 979,901,999,999,999,020,098,000,000,000,000` QIXI
([output.txt:63](output.txt)) — exactly the `value − burn` credited to the pair — and
`amount1Out = 6,895,371,397,404,556,949` WBNB, i.e. the entire reserve minus the `1e7`-wei dust.

### Profit / loss accounting

| | Amount |
|---|---:|
| WBNB attacker held before | 0 |
| WBNB attacker held after | **6.895371397404556949 WBNB** ([output.txt:7](output.txt)) |
| **Net profit** | **+6.895371397404556949 WBNB** |
| Cost to attacker | Gas only; the QIXI came from the underflow |
| Loss to QIXI/WBNB LPs | the pair's entire **6.8954 WBNB** reserve (left with `1e7` wei = `1e-11` WBNB) |

The attacker put in no WBNB and no QIXI of their own.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    actor A as "Attacker contract"
    participant P as "QIXI/WBNB Pair"
    participant W as "WBNB"
    participant Q as "QIXI token"

    Note over P: "Initial reserves<br/>646.62 QIXI / 6.8954 WBNB<br/>k = 4.4587e39"
    Note over A: "holds 0 QIXI"

    A->>W: "balanceOf(Pair) → 6.895371397414556949"
    Note over A: "request out = balance − 1e7 wei"

    A->>P: "swap(0, 6.895371397404556949e18, attacker, data)"
    activate P
    P->>W: "transfer(attacker, 6.8954 WBNB)"
    Note over P: "WBNB sent OUT first<br/>(optimistic flash-swap)"
    P->>A: "pancakeCall(...)"
    activate A
    A->>Q: "transfer(Pair, 999_999_999_999_999e18)"
    Q->>Q: "fee to 10 addresses, unchecked<br/>attacker balance: 0 wraps to about 2^256"
    Q->>Q: "main debit passes SafeMath, 2% burned"
    Q-->>P: "credit ≈ 9.799e14 QIXI"
    A-->>P: "(callback returns)"
    deactivate A
    P->>Q: "balanceOf(Pair) → 9.799e14 QIXI"
    P->>W: "balanceOf(Pair) → 1e7 wei"
    Note over P: "k_after = 9.799e39 ≥ k_before ✔"
    P-->>A: "swap() succeeds"
    deactivate P

    Note over A: "Net +6.8954 WBNB<br/>(entire pool reserve)"
```

### Reserves before and after

```mermaid
flowchart LR
    subgraph Before["Before swap"]
        B["reserveQIXI = 646.62<br/>reserveWBNB = 6.8954<br/>k = 4.4587e39<br/>(WBNB is real value)"]
    end
    subgraph After["After the swap"]
        A["reserveQIXI = 9.799e14 (worthless)<br/>reserveWBNB = 1e7 wei<br/>k = 9.799e39 ≥ k_before"]
    end
    Before -->|"take 6.8954 WBNB out,<br/>pay with QIXI created by the underflow"| After
    A -->|"attacker keeps the WBNB"| Drain(["Pool drained:<br/>real WBNB → attacker,<br/>worthless QIXI → pool"])

    style A fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Drain fill:#c8e6c9,stroke:#2e7d32
```

### Where the transfer should have failed

```mermaid
flowchart TD
    Start(["Pair.swap(0, amount1Out, to, data)"]) --> Send["transfer WBNB out FIRST<br/>(amount1Out = 6.8954 WBNB)"]
    Send --> CB["call pancakeCall(to, ...)"]
    CB --> Repay["attacker with 0 QIXI:<br/>qixi.transfer(pair, ~1e15 QIXI)"]
    Repay --> Fees["⚠️ fee step subtracts from 0<br/>with no check, balance wraps"]
    Fees --> Main["main debit: SafeMath passes,<br/>the balance is now about 2^256"]
    Main --> Credit["pair QIXI balance = 9.799e14"]
    Credit --> K{"balanceQIXI · balanceWBNB<br/>≥ reserveQIXI · reserveWBNB ?"}
    K -- "9.799e39 ≥ 4.4587e39 → YES" --> OK["swap succeeds"]
    K -- no --> Revert["revert 'K'"]
    OK --> Done(["Attacker keeps 6.8954 WBNB"])

    style Fees fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style Done fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style K fill:#fff3e0,stroke:#ef6c00
```

---

## Remediation

1. **Check every balance subtraction.** Use SafeMath in `_basicTransfer`, or compile with Solidity 0.8 or later,
   where `-=` reverts on underflow.
2. **Check the full amount before any side transfer.** If `_transfer` had required
   `balanceOf[from] >= value` on its first line, the fee step could not have run on an empty balance.
3. **Test transfers from an empty account.** One test, "an address with 0 tokens can't send any", would have
   caught this bug.
4. **Don't look for a fix in the pair.** It followed the Uniswap V2 rules. A pool can't protect itself from a
   token that lets anyone create a balance.

---

## Fix

**Use SafeMath in `_basicTransfer` so the fee scatter cannot underflow the sender.** The two raw
`-=` / `+=` in `_basicTransfer` become the token's own SafeMath `sub` / `add`, the same calls every
other balance update in the contract already uses. Nothing else changes: no storage layout, no
constructor, no interface, and the line numbers stay the same.

```diff
      function _basicTransfer(address sender, address recipient, uint256 value) internal returns (bool) {
-        balanceOf[sender] -= value;
-        balanceOf[recipient] += value;
+        balanceOf[sender] = balanceOf[sender].sub(value);
+        balanceOf[recipient] = balanceOf[recipient].add(value);
         emit Transfer(sender, recipient, value);
         return true;
     }
```

**Why it stops the exploit.** The attacking contract holds **0 QIXI**. `_transfer` scatters
`freeToken / 10` (9.99e27 wei) to each of ten pseudo-random addresses through `_basicTransfer`
*before* the main SafeMath debit. On the original token the first scatter wraps the sender's
balance to ~2^256 (the trace shows the attacker's balance slot going `0 → 0xffff…ceb239…`), and
that conjured balance pays the flash-swap. With the fix, the first scatter fails SafeMath's
`require(b <= a)`, so `transfer` reverts (empty revert data), `pancakeCall` and `swap()` revert
with it, and the 6.895371397404556949 WBNB that left the pair is returned. The pair keeps its
full 6.895371397414556949 WBNB. PancakePair itself is unchanged.

**Provenance.** QIXI was a throwaway BSC tax token: there is no post-mortem, fix commit or
patched redeploy. The incident's only public reference is the 8olidity alert, which
[DeFiHackLabs files as "Qixi - Underflow"](https://github.com/SunWeb3Sec/DeFiHackLabs/blob/main/past/2022/README.md#20220803-qixi---underflow).
The patch is ours and removes exactly that cause. Capping or removing the owner's `mmm` mint would not
have prevented this attack.

**Verified with Foundry.** The patched source ([patch/src/Token.sol](patch/src/Token.sol)) is
compiled with the on-chain contract's exact compiler settings (solc 0.4.25, optimizer 200 runs;
the original reproduces the on-chain bytecode). It is etched over the live QIXI token at the fork
block ([patch/runtime/](patch/runtime/0x65f11b2de17c4af7a8f70858d6ccb63aac215697.hex)).
[test/Qixi_patch.sol](test/Qixi_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2022-08-Qixi_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPair` (control, original code) | PASS: a 0-QIXI attacker takes 6.895371397404556949 WBNB, the pair keeps 1e7 wei, the attacker's QIXI balance wraps to ~1.158e77 wei |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts; pair WBNB stays 6.895371397414556949, attacker gets 0 WBNB and keeps 0 QIXI |
| `test_patched_holderTransferStillWorks` (functionality) | PASS: a 100-QIXI holder sends 10 QIXI: debited exactly 10, recipient gets the amount minus the 0.01% scatter and 2% burn, supply unchanged; overdrawing or a zero-balance sender reverts |
| `test_patched_honestSwapStillWorks` (functionality) | PASS: 100 QIXI sent to the pair (97.9902 net of fees) swaps for 0.905451457188096037 WBNB |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" jumps to the SafeMath debit in
`_basicTransfer` where the first fee scatter reverts.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has several
unrelated PoCs that fail to compile under `forge test`'s whole-project build):

```bash
_shared/run_poc.sh 2022-08-Qixi_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block **20,120,884**). Most public BSC RPCs prune
  state that old and fail with `header not found` / `missing trie node`.
- Result: `[PASS] testExploit()`.

Expected tail:

```
Ran 1 test for test/Qixi_exp.sol:Exploit
[PASS] testExploit() (gas: 396413)
Logs:
  [Begin] Attacker WBNB before exploit: 0.000000000000000000
  [End] Attacker WBNB after exploit: 6.895371397404556949

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: GuyInTweet — https://x.com/8olidity/status/1555366421693345792 (QIXI, BSC, ~6.8 BNB).*

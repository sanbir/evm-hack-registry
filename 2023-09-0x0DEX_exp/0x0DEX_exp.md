# 0x0 Privacy DEX (OxODex) Exploit — One Shared Number Remembered an Old Withdrawal of 10 ETH, and It Was Paid Out Five Times

> **Vulnerability classes:** vuln/logic/state-update · vuln/input-validation/missing · vuln/logic/missing-check

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo contains many unrelated
> PoCs that do not whole-compile, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Vulnerable code: [OxODexPool.sol](patch/src/contracts/OxODexPool.sol) without the two lines of [patch/fix.diff](patch/fix.diff).

---

## Key info

| | |
|---|---|
| **Loss** | About **40 ETH** of other users, about $61K. The attacker ends with 39.45 ETH |
| **Vulnerable contract** | `OxODexPool`, function `swapOnWithdrawal()` — implementation [`0x6128d5f7c64dab48a1c66f9d62eaefa1d5aa03ed`](https://etherscan.io/address/0x6128d5f7c64dab48a1c66f9d62eaefa1d5aa03ed#code), behind the proxy [`0x3d18AD735f949fEbD59BBfcB5864ee0157607616`](https://etherscan.io/address/0x3d18AD735f949fEbD59BBfcB5864ee0157607616) |
| **Victims** | Users who had deposited ETH in this pool |
| **Attacker EOA** | [`0xcf28e9b8aa557616bc24cc9557ffa7fa2c013d53`](https://etherscan.io/address/0xcf28e9b8aa557616bc24cc9557ffa7fa2c013d53) |
| **Attacker contract** | [`0xc44ea7650b27f83a6b310a8fed9e9daf2864a65b`](https://etherscan.io/address/0xc44ea7650b27f83a6b310a8fed9e9daf2864a65b) |
| **Attack tx** | `0x00b375f8e90fc54c1345b33c686977ebec26877e2c8cac165429927a6c9bdbec` |
| **Chain / block / date** | Ethereum mainnet / fork at 18,115,707 / September 2023 |
| **Compiler** | source `^0.8.5`; PoC built with Solc 0.8.34 |
| **Bug class** | Old value in a shared variable (`_lastWithdrawal`), and a withdrawal type that the caller could choose |

---

## TL;DR

OxODex was a privacy pool for ETH. You deposit a fixed amount and later withdraw it to another address. There was also a
comfortable function: withdraw and swap the ETH into a token in one step. **This function took the amount for the swap from one
variable that all users share.** Normally the withdrawal writes the right amount into it first. But the caller could choose
another type of withdrawal, and this type didn't write anything. Then the function swapped the amount of an **older** withdrawal.

1. The attacker borrows 11 ETH with a flash loan.
2. They deposit 10 ETH and withdraw them with a swap, in the honest way. The shared variable now says **10 ETH**
   ([output.txt:1673](output.txt)).
3. They deposit only **0.1 ETH** and call the same function, but with the type "Direct". They get their 0.1 ETH back at
   once. The variable still says 10 ETH, and the pool swaps **9.97 ETH** for them ([output.txt:1946](output.txt)).
4. They repeat step 3 until less than 10 ETH remain: four times in all.
5. They sell the USDC, repay the loan and keep **39.45 ETH**.

---

## Background — what OxODex does

A privacy pool hides who withdraws. Users with the same amount, for example 10 ETH, form a group ("ring"). Each of them deposits
together with a public key. For a withdrawal, a user signs with their private key. The special signature proves: "I am one of
this group." It doesn't tell which one. A second value, the *key image*, makes sure that nobody withdraws twice.

There are two types of withdrawals:

| Type | What `withdraw()` does |
|---|---|
| `Direct` | sends the ETH to the user |
| `Swap` | keeps the ETH in the pool and writes the amount into `_lastWithdrawal`. Then `swapOnWithdrawal()` swaps it |

---

## The vulnerable code

### 1. Only one of the two types writes the amount

```solidity
if(withdrawalData.wType == Types.WithdrawalType.Direct){
    _sendFundsWithRelayerFee(withdrawalData.amount - relayerGasCharge, recipient);   // the user gets the ETH
}else{
    _lastWithdrawal = withdrawalData.amount - relayerGasCharge;                      // the ETH is for the swap
}
```
([OxODexPool.sol:308-314](patch/src/contracts/OxODexPool.sol#L308-L314))

### 2. `swapOnWithdrawal()` accepts both types

```solidity
) external {
    require(recipient != address(0), "ZERO_ADDRESS");
                                              // ⚠️ the type comes from the caller and isn't checked
    withdraw(recipient, withdrawalData, relayerGasCharge);

    uint amountIn = _lastWithdrawal;          // ⚠️ may be from an older call
    ...
    router.swapExactETHForTokens{value: amountIn}(amountOut, path, recipient, deadline);
                                              // ⚠️ and _lastWithdrawal isn't deleted
```
(the attacked version; the two missing lines are in [patch/fix.diff](patch/fix.diff))

> The folder `sources/OxODexPool_29d2bc` contains the **repaired** version, which the team deployed after the attack. It has both
> missing lines. An older version of this page showed it as the vulnerable code.

---

## Root cause

**The function assumed that `withdraw()` had just written `_lastWithdrawal`. With the type `Direct` this isn't true.**

| | Honest swap of 10 ETH | Attack with 0.1 ETH and type `Direct` |
|---|---|---|
| `withdraw()` sends to the user | nothing | 0.1 ETH |
| `withdraw()` writes `_lastWithdrawal` | 10 ETH | **nothing, it stays at 10 ETH** |
| The swap uses | 10 ETH | **10 ETH** |
| The user paid in | 10 ETH | 0.1 ETH |

A small part, 0.3%, goes to the project as a fee. So 9.97 ETH are swapped.

### What is not the cause

- **The signature.** An older version of this page said that the attacker forged it. They didn't. They deposited with a public key
  whose private key they knew (it is simply the number 1). So every signature was valid, for their own deposit. The team's
  [post-mortem](https://0x0ai.notion.site/0x0ai/0x0-Privacy-DEX-Exploit-25373263928b4f18b31c438b2a040e33) says the same, and
  the repair doesn't touch the signature check.
- **A double withdrawal.** Each deposit was withdrawn only once.
- **The flash loan.** It only gives 11 ETH to start with.

---

## Preconditions

- The pool holds at least 10 ETH of other users.
- One earlier withdrawal with a swap has set `_lastWithdrawal` to a large amount. The attacker does this themselves.
- The attacker can deposit. Everybody can.

---

## Step-by-step attack walkthrough

| # | Step | The pool | Trace |
|---|---|---|---|
| 1 | Flash loan of 11 WETH from Balancer, without a fee | — | — |
| 2 | Send a few thousandths of an ETH to the pool, so that it holds exactly 40 ETH | 40 ETH | — |
| 3 | Deposit 10 ETH (plus a fee of 0.09) | 50 ETH | [output.txt:1621](output.txt) |
| 4 | `swapOnWithdrawal(10 ETH, type Swap)`: honest, 15,332.63 USDC | 40 ETH; `_lastWithdrawal` = 10 ETH | [output.txt:1673](output.txt), [output.txt:1758](output.txt) |
| 5 | Deposit 0.1 ETH (plus a fee of 0.0009) | 40.1 ETH | [output.txt:1803](output.txt) |
| 6 | **`swapOnWithdrawal(0.1 ETH, type Direct)`**: 0.1 ETH back **and** 15,315.39 USDC | 30 ETH | [output.txt:1855](output.txt), [output.txt:1946](output.txt) |
| 7 | Steps 5 and 6 three more times | 20, 10, 0 ETH | [output.txt:2042](output.txt), [output.txt:2229](output.txt), [output.txt:2416](output.txt) |
| 8 | Sell 76,491.03 USDC for 49.55 ETH | — | — |
| 9 | Repay 11 WETH | — | [output.txt:2597](output.txt) |

---

## Profit / loss accounting (ETH)

| | ETH |
|---|---:|
| Flash loan, borrowed and repaid | +11.0000 − 11.0000 |
| Sent to the pool in step 2 | −0.0036 |
| Deposits with fees: 10.09 + 4 × 0.1009 | −10.4936 |
| The four small deposits, paid back | +0.4000 |
| USDC sold | +49.5520 |
| **Final balance** | **+39.4548** |

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant P as OxODex pool
    participant U as Uniswap

    A->>P: deposit 10 ETH
    A->>P: swapOnWithdrawal(10 ETH, type Swap)
    Note over P: _lastWithdrawal = 10 ETH
    P->>U: swap 9.97 ETH
    U-->>A: 15,333 USDC
    loop 4 times
        A->>P: deposit 0.1 ETH
        A->>P: swapOnWithdrawal(0.1 ETH, type Direct)
        P-->>A: 0.1 ETH back
        rect rgb(255,235,238)
        Note over P: _lastWithdrawal is still 10 ETH
        P->>U: swap 9.97 ETH of other users
        U-->>A: about 15,300 USDC
        end
    end
```

### The two types of withdrawal

```mermaid
flowchart TD
    C["swapOnWithdrawal(0.1 ETH, type)"] --> T{"type?"}
    T -- "Swap" --> S["_lastWithdrawal = 0.1 ETH"]
    S --> S2["swap 0.1 ETH"]
    T -- "Direct" --> D["send 0.1 ETH to the user<br/>_lastWithdrawal stays 10 ETH"]
    D --> D2["swap 10 ETH<br/>of other users"]

    style T fill:#fff3e0,stroke:#ef6c00
    style S2 fill:#c8e6c9,stroke:#2e7d32
    style D fill:#ffcdd2,stroke:#c62828
    style D2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Why each magic number

- **10 ETH**: the largest amount for a deposit that the attacker used. It decides how much each round steals.
- **0.1 ETH**: a small amount that the pool accepts. The attacker gets it back; only the fee of 0.0009 ETH is lost.
- **The first small payment**: the pool then holds a multiple of 10 ETH, so nothing remains at the end.
- **Private key 1**: any key works. With 1, the signature is easy to calculate inside a contract.

---

## Remediation

1. **Set the type in the function itself.** `swapOnWithdrawal()` is only for swaps, so it must not ask the caller. See the Fix
   section.
2. **Return the amount from `withdraw()`** and don't pass it through a stored variable. Then there is no old value.
3. **If you must use such a variable, delete it after use**, and stop if it is empty.
4. **Test every combination of the caller's options.** A test "swap with type Direct" would have shown the bug.

---

## Fix

**Force swap withdrawals to record their own amount, and clear it after the swap.**
`swapOnWithdrawal()` now sets `withdrawalData.wType = Swap` itself before calling `withdraw()`,
and resets `_lastWithdrawal` to 0 after the Uniswap swap. Two lines; no storage layout change, no
interface change. This is the fix 0x0 shipped in its redeployed pool implementation
[`0x29d2bc…`](https://etherscan.io/address/0x29d2bcf0d70f95ce16697e645e2b76d218d66109#code).

```diff
     ) external {
         require(recipient != address(0), "ZERO_ADDRESS");
         
+        withdrawalData.wType = Types.WithdrawalType.Swap;
         withdraw(
             recipient, 
             withdrawalData,
     ...
             recipient, 
             deadline
         );
-        
+        _lastWithdrawal = 0;
         emit Swap(tokenOut, withdrawalData.amount, amountIn);
     }
```

**Why it stops the exploit.** The drain depends on calling `swapOnWithdrawal()` with
`wType = Direct`: `withdraw()` then pays the caller's 0.1 ETH straight back and leaves
`_lastWithdrawal` at the 10 ETH written by the attacker's first, honest swap, which the swap then
spends again from other users' ETH. With the fix every swap withdrawal is a `Swap`, so `withdraw()`
writes the current call's own amount to `_lastWithdrawal`, and the slot is emptied after each swap.
Replaying the attack, the first 10 ETH swap goes through as before, but each 0.1 ETH round now
swaps only 0.0997 ETH (its own deposit minus the 0.3% relayer fee). The pool's balance stays at
40 ETH, so the `while (pool.balance >= 10 ether)` loop never ends; after 8 rounds the attacker
cannot pay the next 0.1009 ETH deposit and the whole transaction reverts. The pool keeps its
39.9964 ETH.

**Provenance.** The exploited proxy `0x3d18…7616` delegated to implementation
[`0x6128d5…`](https://etherscan.io/address/0x6128d5f7c64dab48a1c66f9d62eaefa1d5aa03ed#code)
at the fork block. The same deployer (`0x27a94d…`) deployed `0x29d2bc…` at block 18,123,127,
after the attack (block 18,115,707); its verified source differs from `0x6128d5…` only in the two
lines above. [patch/src/contracts/OxODexPool.sol](patch/src/contracts/OxODexPool.sol) is
byte-identical to it, and the compiled patched runtime equals the deployed `0x29d2bc…` runtime
apart from the metadata hash. 0x0's
[post-mortem](https://0x0ai.notion.site/0x0ai/0x0-Privacy-DEX-Exploit-25373263928b4f18b31c438b2a040e33)
gives the same cause (the caller-chosen withdrawal type in `swapOnWithdrawal()`) and states that the
ring signatures were not broken. That matches the PoC: the signature it builds is a valid LSAG
signature by the holder of private key 1 (public key `(1, 2)`, the curve generator), a key the
attacker itself put into each ring with its deposit, so `LSAG.verify` is right to accept it and the
fix leaves `LSAG` unchanged. The source in `sources/OxODexPool_29d2bc/` is this fixed redeploy, not
the exploited `0x6128d5…` implementation, which has neither of the two lines.

**Verified with Foundry.** The patched source
([patch/src/contracts/OxODexPool.sol](patch/src/contracts/OxODexPool.sol)) is compiled with the
on-chain implementation's exact compiler settings (solc 0.8.18, optimizer 1000 runs) and etched over
`0x6128d5…` at the fork block
([patch/runtime/](patch/runtime/0x6128d5f7c64dab48a1c66f9d62eaefa1d5aa03ed.hex)).
[test/0x0DEX_patch.sol](test/0x0DEX_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2023-09-0x0DEX_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_poolDrained` (control, original code) | PASS: pool 39.9964 → 0 ETH, attacker keeps 39.4548 ETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the attack reverts; pool stays at 39.9964 ETH, attacker 0 ETH |
| `test_patched_staleAmountNotReused` (10 ETH swap, then 0.1 ETH swap sent as `Direct`) | PASS: `_lastWithdrawal` is 0 after the first swap; the second pays out exactly its 0.1 ETH (153.24 USDC vs 15,332.63 USDC for the 10 ETH swap) |
| `test_patched_directWithdrawStillWorks` (plain `withdraw()`) | PASS: the depositor gets exactly 1 ETH back; a second withdrawal from the ring reverts `ALL_FUNDS_WITHDRAWN` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `swapOnWithdrawal()`. "Go to the fix" jumps to the line that
overrides the attacker's `Direct` type on the first 0.1 ETH round.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has many
unrelated PoCs that fail to compile under a whole-project `forge build`):

```bash
_shared/run_poc.sh 2023-09-0x0DEX_exp -vvvvv
```

- RPC: a mainnet **archive** endpoint is required (fork block 18,115,707, Sept 2023). The project's
  `foundry.toml` defines the `mainnet` alias used by `vm.createSelectFork("mainnet", 18_115_707)`.
- Result: `[PASS] testExploit()` with the attacker ending on ~39.45 ETH from a 0-ETH start.

Expected tail ([output.txt](output.txt)):

```
emit log_named_decimal_uint(key: "Attacker ETH balance after exploit", val: 39454816188631645050 [3.945e19], decimals: 18)
Suite result: ok. 1 passed; 0 failed; 0 skipped
Ran 1 test suite: 1 tests passed, 0 failed, 0 skipped (1 total tests)
```

---

*References: attacker's own write-up (0x0 Privacy DEX Exploit, 0x0ai Notion); verified exploit
contract on Etherscan `0xc44ea7650b27f83a6b310a8fed9e9daf2864a65b`; SlowMist / DeFiHackLabs (OxODex,
Ethereum, ~$61K).*

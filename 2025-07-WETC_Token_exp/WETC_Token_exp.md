# WETC Token Exploit — A Transfer to a Whitelisted Address Takes the Tokens From the Pair Twice

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/incorrect-state-transition · vuln/defi/pair-reserve-desync

> One-liner: WETC's transfer-tax routes **100% of any "buy" (transfer *from* the pair) away to fee wallets**, so calling PancakeSwap's `skim()` repeatedly silently deletes WETC from the pool's balance; a following `sync()` writes the collapsed balance into the reserves, detonating the price so the attacker can dump WETC for ~101k USDT.

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo does not whole-compile, so this PoC was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [contracts_WETC.sol](sources/WETC_E7f12B/contracts_WETC.sol).

---

## Key info

| | |
|---|---|
| **Loss** | ~$101k — attacker walked off with **101,421.95 USDT** (net **+101,395.4 USDT**) drained from the BUSD/WETC (USDT-paired) PancakeSwap V2 pool |
| **Vulnerable contract** | `WETC` — [`0xE7f12B72bfD6E83c237318b89512B418e7f6d7A7`](https://bscscan.com/address/0xE7f12B72bfD6E83c237318b89512B418e7f6d7A7#code) |
| **Victim pool** | USDT/WETC PancakeSwap V2 pair — `0x8e2cc521b12dEBA9A20EdeA829c6493410dAD0E3` (named `busd_wetc_cakeLP` in the PoC, but `token0 = USDT 0x55d3…7955`) |
| **Flash-loan source** | PancakeSwap V3 pool `0x92b7807bF19b7DDdf89b706143896d05228f3121` (1,000,000 USDT, 0.01% fee) |
| **Attacker EOA / contract** | `0x7e7c1f0d567c0483f85e1d016718e44414cdbafe` |
| **Fee-sink wallets** | `0x78bb09F285fa0b4005E131124175F50627347a5a` (90% buy / 18% sell), `0x419D7E35CAA34487a575dEc6C7aB74699b6BDe49` (10% buy / 2% sell) |
| **Attack tx** | [`0x2b6b411adf6c452825e48b97857375ff82b9487064b2f3d5bc2ca7a5ed08d615`](https://bscscan.com/tx/0x2b6b411adf6c452825e48b97857375ff82b9487064b2f3d5bc2ca7a5ed08d615) |
| **Chain / block / date** | BSC / 54,333,337 / 2025-07-17 |
| **Compiler** | Solidity v0.8.17, optimizer **200 runs** |
| **Bug class** | A missing `return`: transfers from or to a whitelisted address are executed twice |

---

## TL;DR

WETC had a list of special addresses that pay no tax. When one of them sent or received tokens, the code made the transfer and then forgot to stop. It continued and made the same transfer again, this time as a normal trade with tax. The attacker told the trading pair to send tokens to such an address. The pair paid twice and lost 99% of its WETC. After that, a normal amount of WETC was enough to buy almost all USDT in the pair.

1. The attacker borrows 1,000,000 USDT and buys 6,994,608 WETC for 250,000 USDT, at the normal price
   ([output.txt:1588](output.txt), [output.txt:1627](output.txt)).
2. They send WETC to the pair and call `skim()` with a **whitelisted address** as the receiver
   ([output.txt:1656](output.txt)).
3. The pair sends **2,826,628 WETC** to this address ([output.txt:1665](output.txt)) and then **another 2,826,628 WETC**
   to two fee wallets ([output.txt:1678-1679](output.txt)).
4. `sync()` saves the result: the WETC reserve falls from 2,849,424 to **22,795** ([output.txt:1694](output.txt)). A second
   round brings it down to **912** ([output.txt:1759](output.txt)).
5. The attacker sells 3,433,968 WETC for **351,495.40 USDT** ([output.txt:1783](output.txt)), repays the loan and keeps
   **101,395.40 USDT**.

---

## Background — what WETC does

WETC is a BSC token with a tax and a PancakeSwap pair with USDT. Its transfer function has four paths:

| Case | What should happen |
|---|---|
| Sender or receiver is on the whitelist (`whiteAddress = 1`) | move the tokens without tax |
| Somebody adds or removes liquidity | move the tokens without tax |
| Tokens leave the pair (a buy) | tax, then move the rest |
| Tokens enter the pair (a sell) | tax, then move the rest |

At the time of the attack the buy tax was **100%**: 90% to one wallet and 10% to another. A buyer got nothing. The sell tax was
20%.

`skim(to)` is a standard function of the pair, and anyone can call it. If the pair has more tokens than its saved reserve,
`skim` sends the extra tokens to `to`.

---

## The vulnerable code

```solidity
if(whiteAddress[from] == 1 || whiteAddress[to] == 1){
    super._transfer(from,to,amount);        // first transfer
                                            // ⚠️ no return here
}

(uint256 addLP, uint256 removeLP) = _isLiquidity(from, to);
if (addLP>0 || removeLP>0) {
    ...
    return;                                 // this branch does have a return
}
if(from == pairAddress){
    transferBuy(from,to,amount);            // ⚠️ second transfer of the same amount
}else if(to == pairAddress){
    transferSell(from,to,amount);
}else{
    super._transfer(from,to,amount);
}
```
([contracts_WETC.sol:61-84](sources/WETC_E7f12B/contracts_WETC.sol#L61-L84))

---

## Root cause — why it was possible

**The whitelist branch doesn't end the function.** `skim()` asked WETC to send 2,826,628 tokens from the pair to
`0xB213171c9a803997B44842d0361e742e1E6691fc`. This address was on the whitelist. WETC made the transfer, continued, and
handled the same transfer as a buy.

The balance of the pair in the first round:

| | WETC in the pair |
|---|---:|
| Saved reserve | 2,849,424 |
| After the attacker's transfer | 5,676,052 |
| After the first payment to `0xB213…` | 2,849,424 |
| After the second payment to the fee wallets | **22,795** |

A correct `skim()` ends in the third row: the balance is equal to the reserve again.

The attacker didn't receive these tokens. They don't need them. They only need the pair to have almost no WETC left.

### What is not the cause

- **The 100% buy tax.** It is unfair to buyers, but it can't empty the pair. With only the tax, `skim()` sends the 2,826,628
  tokens to the fee wallets instead of the receiver. They leave the pair once, and the balance is equal to the reserve. The
  attack needs a whitelisted receiver.
- **`skim()` and `sync()`.** They are public in every such pair and safe with a normal token.
- **The first swap.** The attacker paid 250,000 USDT for 71% of the WETC. This is the normal price.

---

## Preconditions

- One address on the whitelist. Anyone can read the list, and the address doesn't have to help.
- WETC tokens. The attacker buys them with the flash loan.
- No special rights are needed.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | USDT in the pair | WETC in the pair | Trace |
|---|---|---:|---:|---|
| 0 | Start | 101,588.97 | 9,844,031.52 | [output.txt:1595](output.txt) |
| 1 | Flash loan of 1,000,000 USDT from PancakeSwap V3 | | | [output.txt:1588](output.txt) |
| 2 | Buy 6,994,608 WETC for 250,000 USDT, without tax | 351,588.97 | 2,849,423.60 | [output.txt:1626](output.txt) |
| 3 | Send 3,533,285 WETC to the pair. 20% tax, 2,826,628 arrive | 351,588.97 | 5,676,051.81 (real balance) | [output.txt:1649](output.txt) |
| 4 | **`skim()` to the whitelisted address: two payments** | 351,588.97 | **22,795.39** | [output.txt:1665-1679](output.txt) |
| 5 | `sync()` | 351,588.97 | 22,795.39 | [output.txt:1694](output.txt) |
| 6 | The same again with 27,354 WETC | 351,588.97 | **911.82** | [output.txt:1698-1759](output.txt) |
| 7 | Sell 3,433,968 WETC, without tax | **93.57** | 3,434,880.00 | [output.txt:1792](output.txt) |
| 8 | Repay 1,000,100 USDT | | | [output.txt:1798](output.txt) |

Steps 2 and 7 pay no tax because of a small trick. In step 2 the attacker also takes 1,000 wei of USDT, and before step 7 they
send 10,000 wei of USDT to the pair ([output.txt:1597](output.txt), [output.txt:1764](output.txt)). For WETC this looks like
removing and adding liquidity.

### Profit accounting (USDT)

| Item | USDT |
|---|---:|
| Paid for WETC | −250,000.00 |
| Received for WETC | +351,495.40 |
| Flash loan fee | −100.00 |
| **Profit** | **+101,395.40** |

The attacker had 26.54 USDT before and 101,421.95 USDT after ([output.txt:1564-1565](output.txt)).

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant P as USDT/WETC pair
    participant W as WETC token
    participant X as Whitelisted address
    participant F as Fee wallets

    A->>P: buy 6.99M WETC for 250,000 USDT
    loop 2 times
        A->>P: send WETC
        A->>P: skim(whitelisted address)
        P->>W: send the extra WETC
        rect rgb(255,235,238)
        W->>X: the full amount from the pair
        Note over W: no return
        W->>F: the full amount from the pair again
        end
        A->>P: sync()
    end
    Note over P: 912 WETC left
    A->>P: sell 3.43M WETC
    P-->>A: 351,495 USDT
```

### One transfer, two payments

```mermaid
flowchart TD
    S["skim(): the pair sends 2,826,628 WETC"] --> Q{"Receiver on the whitelist?"}
    Q -->|"yes"| T1["Send 2,826,628"]
    T1 -->|"missing return"| T2["Buy path<br/>send 2,826,628 again"]
    T1 -.->|"fixed code"| E["Stop"]
    T2 --> R["22,795 WETC left in the pair"]

    style T2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style R fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style E fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Add `return` to the whitelist branch.** One line stops this attack.
2. **Use `if / else if / else` for paths that exclude each other.** Then a forgotten `return` can't cause this bug.
3. **Test every path for one rule:** the sender's balance must fall by exactly `amount`.
4. **Don't put special addresses into trading logic.** Each exception is one more path to test.
5. **Don't guess liquidity actions from the pair's balances.** A few wei were enough to avoid the tax.

---

## Fix

**Return after the whitelisted transfer so it is not processed a second time.** `_transfer`
gets one added line: `return;` at the end of the whitelist branch. A transfer from or to a
whitelisted address is then moved once, by `super._transfer`, and no longer also runs the
liquidity/buy/sell path below it. Nothing else changes: no storage layout, constructor or
interface change, and the tax configuration is left as it was.

```diff
         require(amount > 0, "transfer amount to small");
         if(whiteAddress[from] == 1 || whiteAddress[to] == 1){
             super._transfer(from,to,amount);
+            return;
         }
         
         (uint256 addLP, uint256 removeLP) = _isLiquidity(from, to);
```

**Why it stops the exploit.** The skim recipient `0xB213…6691fc` is whitelisted in WETC
(`whiteAddress = 1` at the fork block). In the original run, `skim()`'s
`WETC.transfer(0xB213…, 2,826,628 WETC)` takes the whitelist branch, which moves the full
2,826,628 WETC to `0xB213…`, then falls through into `transferBuy`, which moves the same
2,826,628 out of the pair again to the two fee wallets (2,543,965 + 282,663). The pair is
debited twice, its WETC balance drops from 5,676,052 to 22,795 while `reserve1` still says
2,849,424, and `sync()` writes the crashed balance into the reserve. With the `return`, the
pair loses exactly the excess, its balance equals its reserve again and `sync()` has nothing
to change: both rounds leave the WETC reserve at 2,849,424 instead of 22,795 and then 912.
The final dump of 3.43M WETC then cannot buy 351,495 USDT from the pool, so `swap()` reverts
with `Pancake: K` and the whole flash loan unwinds. The pool keeps its 101,588.97 USDT and
9,844,031.52 WETC.

**Provenance.** Verichains' post-mortem
([The WETC Double-Spend](https://blog.verichains.io/p/the-wetc-double-spend)) names this as
the root cause: the transfer runs twice when the sender or recipient is whitelisted, and the
attacker `skim()`s to a whitelisted address. No fix commit or fixed redeploy of WETC was
found, so the one-line code change is ours; it is item 1 of the Remediation above. The skim
recipient is whitelisted, and the trace shows the full excess going
to `0xB213…` *and* to the fee wallets. The 100% buy tax alone would not desync the pair: a
tax-only `skim()` removes exactly the excess, leaving the balance equal to the reserve.

**Verified with Foundry.** The patched source ([patch/src/contracts/WETC.sol](patch/src/contracts/WETC.sol))
is compiled with the on-chain contract's exact compiler settings (Solidity 0.8.17, optimizer
200 runs) and etched over the live WETC at the fork block
([patch/runtime/](patch/runtime/0xe7f12b72bfd6e83c237318b89512b418e7f6d7a7.hex)).
[test/WETC_Token_patch.sol](test/WETC_Token_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2025-07-WETC_Token_exp --match-path test/WETC_Token_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_skimSyncDrainsPool` (control, original code) | PASS: attacker nets 101,395.40 USDT; pair USDT 101,588.97 → 93.57 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `Pancake: K`; attacker holds 0 USDT; pair reserves stay 101,588.97 USDT / 9,844,031.52 WETC |
| `test_patched_whitelistedTransferMovesAmountOnce` (functionality) | PASS: `skim()` to the whitelisted address delivers the whole 800 WETC excess and leaves balance = reserve, `sync()` changes nothing; a whitelisted sender is debited once; a plain transfer is unchanged |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed WETC. "Go to the fix" stops on the whitelisted transfer inside the
first `skim()`, which now returns instead of running the buy tax on top.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella DeFiHackLabs repo has several unrelated
PoCs that fail to compile under a whole-project `forge build`):

```bash
_shared/run_poc.sh 2025-07-WETC_Token_exp -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 54,333,337). `foundry.toml` uses
  `https://bsc-mainnet.public.blastapi.io`, which serves historical state at that block; most pruned public BSC
  RPCs fail with `header not found` / `missing trie node`.
- Result: `[PASS] testExploit()` with attacker USDT rising from 26.54 → 101,421.95.

Expected tail:

```
[PASS] testExploit() (gas: 376695)
  Attacker Before exploit USDT Balance: 26.542161622221038197
  Attacker After exploit USDT Balance: 101421.945731742335963396

Suite result: ok. 1 passed; 0 failed; 0 skipped
```

---

*Reference: post-mortem — https://t.me/evmhacks/78?single (WETC, BSC, ~$101K).*

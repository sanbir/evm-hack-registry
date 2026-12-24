# BGLD (BlackGold) Exploit — The Token Takes Its Fee on Top From the Sender, So `skim()` Empties the Pool

> **Vulnerability classes:** vuln/defi/pair-reserve-desync · vuln/logic/fee-calculation · vuln/oracle/price-manipulation

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at
> [this project folder](.) (the umbrella DeFiHackLabs repo
> contains many unrelated PoCs that do not build, so this one was extracted).
> Full verbose trace: [output.txt](output.txt).
> Verified vulnerable source: [BlackGold.sol](sources/BlackGold_C2319E/BlackGold.sol) (old BGLD).

---

## Key info

| | |
|---|---|
| **Loss** | ~**18,063.36 USDT** + **8.80 WBNB** leftover (attacker ends with both) |
| **Vulnerable contract** | old BGLD token (`BlackGold`, function `_transfer`) — [`0xC2319E87280c64e2557a51Cb324713Dd8d1410a3`](https://bscscan.com/address/0xC2319E87280c64e2557a51Cb324713Dd8d1410a3#code) |
| **Victim pools** | `WBNB/oldBGLD` `0x7526cC9121Ba716CeC288AF155D110587e55Df8b`, `oldBGLD/DEBT` `0x429339fa7A2f2979657B25ed49D64d4b98a2050d`, `newBGLD/DEBT` `0x559D0deAcAD259d970f65bE611f93fCCD1C44261` |
| **Tokens** | oldBGLD `0xC2319E87280c64e2557a51Cb324713Dd8d1410a3` (8 dec, fee-on-transfer), newBGLD `0x169f715CaE1F94C203366a6890053E817C767B7C` (8 dec), DEBT `0xC632F90affeC7121120275610BF17Df9963F181c` (8 dec) |
| **Attacker EOA** | `0x3936adabe6e6c2d5a17c45B612A56Dc9eaCC3312` (per BlockSec) |
| **Attacker contract** | `0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496` (PoC `ContractTest`) |
| **Attack tx** | [`0xea108fe94bfc9a71bb3e4dee4a1b0fd47572e6ad6aba8b2155ac44861be628ae`](https://bscscan.com/tx/0xea108fe94bfc9a71bb3e4dee4a1b0fd47572e6ad6aba8b2155ac44861be628ae) |
| **Chain / block / date** | BSC / **23,844,529** / **Dec 12, 2022** |
| **Compiler** | See [the token's _meta.json](sources/BlackGold_C2319E/_meta.json) |
| **Bug class** | Transfer fee charged on top of the amount, so a PancakeSwap pair loses its own tokens when it sends some |

---

## TL;DR

Old BGLD has a transfer fee of 10%. Most tokens take such a fee **out of** the amount: you send 100, the other person gets
90. Old BGLD takes it **on top**: you send 100, the other person gets 100, and you pay 110. For a trading pool this is
dangerous. A pool has a public function `skim()`, which sends away tokens that don't belong to its reserves. With old BGLD,
the pool pays another 10% from its reserves each time. The attacker made this amount so large that the pool lost
everything. With almost no BGLD in the pool, one single BGLD could buy all the WBNB.

1. The attacker borrows 125 WBNB and buys most of the old BGLD of the pool. 174,353 BGLD stay there
   ([output.txt:1639](output.txt)).
2. They send ten times this amount to the pool, 1,743,531 BGLD, and call `skim()` ([output.txt:1658](output.txt)). The pool
   sends the same amount back **and pays 174,353 BGLD as a fee: everything it has.**
3. They call `sync()`. The pool accepts the new balance: **0.00000005 BGLD** ([output.txt:1682](output.txt)).
4. They sell 1 BGLD and get 133.80 WBNB, all that the pool has ([output.txt:1716](output.txt)).
5. They do the same in the BGLD/DEBT pool ([output.txt:1896](output.txt)).
6. They still have the BGLD that they bought in both pools. The project's normal migration changes them into new BGLD, and
   they sell those. The final profit is **18,063.36 USDT and 8.80 WBNB** ([output.txt:2069-2072](output.txt)).

---

## Background — the BlackGold migration

The project was replacing its token. Users could give old BGLD to the contract `BlackGoldMigration` and receive the same
number of new BGLD plus a bonus of 10%. A third token, DEBT, was traded against both.

All three tokens have 8 decimals. The pools before the attack:

| Pool | Side 1 | Side 2 |
|---|---:|---:|
| WBNB / old BGLD | 8.795 WBNB | 2,317,430 old BGLD |
| old BGLD / DEBT | 2,020,572 old BGLD | 228.91 DEBT |
| new BGLD / DEBT | 100,377,727 new BGLD | 42,920.86 DEBT |

**`skim()` and `sync()`.** A PancakeSwap pair remembers its balances in its *reserves*. If somebody sends tokens directly to
the pair, its balance becomes larger than its reserves. `skim()` sends the difference to anyone who asks. `sync()` does the
opposite: it changes the reserves to the current balance. Both functions are public and normally harmless.

---

## The vulnerable code

```solidity
_balances[sender] = _balances[sender].sub(amount, ...);        // the sender pays the amount
_balances[recipient] = _balances[recipient].add(amount);       // the recipient gets all of it

if (!_isExcludedFromFee[sender] && !_isExcludedFromFee[recipient]) {
    // Subtract fees
    _balances[sender] = _balances[sender].sub(miningFee, ...);    // ⚠️ and the sender pays 4% more
    _balances[sender] = _balances[sender].sub(liquidityFee, ...); // ⚠️ and 4% more
    _burn(sender, burnFee);                                       // ⚠️ and 2% more
```
([BlackGold.sol:654-672](sources/BlackGold_C2319E/BlackGold.sol#L654-L672))

And PancakeSwap's `skim()` sends exactly the difference between balance and reserve. It doesn't know that sending costs extra.

---

## Root cause — why it was possible

**When the pair is the sender, the pair pays the fee.** This happens in every purchase of old BGLD, and it's a small loss. With
`skim()` anyone can make the pair send any amount, as often as they like, and the fee grows with the amount. If
the attacker sends 10 times the reserve, the fee is 10% of that: exactly the whole reserve.

| WBNB / old BGLD pool | old BGLD |
|---|---:|
| Reserve after the purchase | 174,353.07 |
| The attacker sends to the pool | + 1,743,530.73 |
| `skim()` sends back to the attacker | − 1,743,530.73 |
| The pool pays the 10% fee | − 174,353.07 |
| **What is left** | **0.00000005** |

After `sync()` this becomes the official reserve, and the price of BGLD in this pool rises about 3.5 trillion times.

### What is not the cause

- **`migrate()`.** An older version of this page said that the migration creates tokens from nothing. It doesn't. It takes
  `balance × 10/11 − 1`, because old BGLD adds the 10% fee on top. Amount and fee together are the whole balance. After
  `migrate()` the attacker has 11 raw units left, which is nothing. The attacker used this function only to change their BGLD
  into something that they could sell.
- **The second `migrate()`.** It isn't a repetition with leftovers. It changes the old BGLD that came out of the second pool.
- **Transfer fees in general.** A fee that is taken out of the amount doesn't have this problem. The pair then sends 100 and
  loses 100.
- **PancakeSwap.** `skim()` and `sync()` work as designed.

---

## Preconditions

- The pair isn't on the token's list of accounts without a fee.
- The attacker has about ten times as many old BGLD as the pool. They buy them from the same pool first.
- 125 WBNB for some seconds, from a DODO flash loan without a fee.

---

## Attack walkthrough (numbers from [output.txt](output.txt))

| # | Step | Result | Trace |
|---|---|---|---|
| 1 | Borrow 125 WBNB from DODO | +125 WBNB | [output.txt:1604](output.txt) |
| 2 | Buy 1,948,252 old BGLD for 125 WBNB | the pool has 174,353 BGLD and 133.80 WBNB | [output.txt:1639](output.txt) |
| 3 | **Send 1,743,531 BGLD, `skim()`, `sync()`** | the pool has 5 raw units of BGLD | [output.txt:1682](output.txt) |
| 4 | Sell 1 BGLD | +133.80 WBNB; the pool is empty | [output.txt:1716](output.txt) |
| 5 | Repay 125 WBNB | 8.80 WBNB and 1,773,898 old BGLD remain | [output.txt:1724](output.txt) |
| 6 | `migrate()` | 1,951,287 new BGLD, with the bonus | [output.txt:1741-1776](output.txt) |
| 7 | Sell new BGLD | +736.20 DEBT | [output.txt:1777-1816](output.txt) |
| 8 | Borrow 9,500 DEBT with a flash swap | +9,500 DEBT | [output.txt:1818](output.txt) |
| 9 | Buy 1,778,640 old BGLD in the second pool | the pool has 64,068 BGLD and 10,465.10 DEBT | [output.txt:1853](output.txt) |
| 10 | **Send 640,679 BGLD, `skim()`, `sync()`** | the pool has 5 raw units of BGLD | [output.txt:1896](output.txt) |
| 11 | Sell 1 BGLD | +10,465.10 DEBT; the pool is empty | [output.txt:1900-1936](output.txt) |
| 12 | Repay 9,523.81 DEBT | — | [output.txt:1938-1950](output.txt) |
| 13 | `migrate()` again | 1,886,028 new BGLD | [output.txt:1954-1989](output.txt) |
| 14 | Sell new BGLD | +695.33 DEBT | [output.txt:1990-2028](output.txt) |
| 15 | Sell 1,636.62 DEBT | **+18,063.36 USDT** | [output.txt:2031-2065](output.txt) |

---

## Profit / loss accounting

| Where the money came from | Amount |
|---|---:|
| All WBNB of the first pool | 8.80 WBNB |
| All DEBT of the second pool | 228.90 DEBT |
| Sale of new BGLD, first time | 736.20 DEBT |
| Sale of new BGLD, second time | 695.33 DEBT |
| Fee of the flash swap | −23.81 DEBT |
| **Sum in DEBT** | **1,636.62 DEBT = 18,063.36 USDT** |

Most of the money came from the new BGLD/DEBT pool. The attacker had received the old BGLD for almost nothing and
could therefore sell a lot of new BGLD.

---

## Diagrams

### Attack sequence

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant P as WBNB/BGLD pool
    participant M as Migration
    participant D as DEBT and USDT pools

    A->>P: buy BGLD with 125 borrowed WBNB
    A->>P: send 1,743,531 BGLD
    rect rgb(255,235,238)
    A->>P: skim()
    P-->>A: 1,743,531 BGLD
    Note over P: pays 174,353 BGLD as a fee, nothing is left
    end
    A->>P: sync()
    A->>P: sell 1 BGLD
    P-->>A: 133.80 WBNB
    Note over A,D: the same trick again in the BGLD/DEBT pool
    A->>M: change old BGLD to new BGLD
    A->>D: sell new BGLD, then DEBT
    D-->>A: 18,063 USDT
```

### Two kinds of transfer fees

```mermaid
flowchart TD
    T["The pool sends 100 tokens<br/>with a 10% fee"]
    T --> A["Fee out of the amount"]
    T --> B["Fee on top (old BGLD)"]
    A --> A1["Pool pays 100<br/>Receiver gets 90"]
    B --> B1["Pool pays 110<br/>Receiver gets 100"]
    B1 --> C["The extra 10 come<br/>from the reserves"]

    style A1 fill:#c8e6c9,stroke:#2e7d32
    style B1 fill:#fff3e0,stroke:#ef6c00
    style C fill:#ffcdd2,stroke:#c62828,stroke-width:2px
```

---

## Remediation

1. **Take the fee out of the amount.** The sender must never lose more than the number that it sends. See the Fix section.
2. **Or don't charge the pair.** If the pair is on the list of accounts without a fee, `skim()` is harmless.
3. **Test the token together with a real pair.** Send tokens to the pair, call `skim()` and `sync()`, and check that the
   reserve is the same as before.
4. **Before you list a token, check who pays the fee.** If a transfer of `x` costs the sender more than `x`, every pool with
   this token can be emptied.

---

## Fix

**Take old BGLD's transfer fee out of the amount, not on top from the sender.** Old BGLD's
`_transfer()` debited the sender `amount` and then another 10% (4% mining, 4% liquidity, 2% burn).
The patch debits the sender exactly `amount` and takes the same three fees out of what the recipient
receives. `BlackGoldMigration.migrate()` gets a companion change: its `(balance * 10 / 11) - 1` pull
was sized for the fee-on-top, so it now pulls the caller's whole balance. No storage layout, interface
or fee rate changes.

```diff
     function _transfer(
         address sender,
@@
         uint256 burnFee = onePercent.mul(2);
         uint256 miningFee = onePercent.mul(4);
         uint256 liquidityFee = onePercent.mul(4);
-
-        if (!_isExcludedFromFee[sender]) {
-            require(
-                _balances[sender] >
-                    amount.add(miningFee).add(liquidityFee).add(burnFee),
-                "BEP20: transfer amount + fees exceeds balance"
-            );
-        }
 
         _balances[sender] = _balances[sender].sub(
             amount,
@@
         _balances[recipient] = _balances[recipient].add(amount);
 
         if (!_isExcludedFromFee[sender] && !_isExcludedFromFee[recipient]) {
-            // Subtract fees
-            _balances[sender] = _balances[sender].sub(
+            // Subtract fees from what the recipient receives, not from the sender
+            _balances[recipient] = _balances[recipient].sub(
                 miningFee,
                 "BEP20: miningFee amount exceeds balance"
             );
-            _balances[sender] = _balances[sender].sub(
+            _balances[recipient] = _balances[recipient].sub(
                 liquidityFee,
                 "BEP20: liquidityFee amount exceeds balance"
             );
-            _burn(sender, burnFee);
+            _burn(recipient, burnFee);
```

```diff
     function migrate() external whenNotPaused {
         uint256 balance = tokenV1.balanceOf(_msgSender());
         require(balance > 0, "Migration: no tokens to migrate");
-        uint256 maxTransferAmount = balance;
-        // we need to take fees into account
-        if (!tokenV1.isExcludedFromFee(_msgSender())) {
-            // we usually divide by 1.1 to get the max transfer amount including fees
-            // but solidity needs integer division, so we multiply by it's inverse 10 / 11 instead
-            // and then subtract 1 to work with the v1 smart contract issues
-            maxTransferAmount = ((balance * 10) / 11) - 1;
-        }
-        tokenV1.transferFrom(_msgSender(), address(this), maxTransferAmount);
+        // v1 takes its fee out of the transferred amount, so the whole balance is pulled
+        tokenV1.transferFrom(_msgSender(), address(this), balance);
         // now we give the total initial balance they had of v1 in v2
         tokenV2.transfer(_msgSender(), balance);
```

**Why it stops the exploit.** The lever in both pool manipulations is the donate-then-`skim()` step.
The attacker sends 10x the pair's oldBGLD balance into the pair and calls `skim()`. The pair then
transfers out the surplus, and on the original token that transfer also charges the pair 10% of the
surplus from its own reserves. In the WBNB/oldBGLD pool the skim of 174,353,073,384,360 raw cost the
pair 191,788,380,722,790, leaving 5 wei. `sync()` then records 5 wei as the reserve, and a 1-oldBGLD
swap pulls out 133.8 WBNB. The same trick on oldBGLD/DEBT produced the DEBT that, together with the
newBGLD from migrating the drained oldBGLD, became 18,063 USDT. On the patched token a pair loses
exactly what it transfers, so `skim()` can only hand out the surplus and `sync()` finds the old
reserve. In this PoC's replay the patched swap leaves the pair with 36,917,826,031,835 raw oldBGLD
(not 17,435,307,338,435), and the attacker nets 175,342,668,240,631 after the fee. The
10x donation (369,178,260,318,360) is more than the attacker holds, so the flash-loan callback
reverts with `BEP20: transfer amount exceeds balance`. Every pool keeps its reserves, `migrate()` is
never reached, and the attacker ends with 0 USDT.

**Provenance.** Derived. DeFiHackLabs files BGLD as a deflationary-token flash-loan price
manipulation and links a BlockSec thread ([post on X](https://twitter.com/BlockSecTeam/status/1602335214356660225)),
which could not be read. No BlackGold fix or redeploy was found. The trace above shows the mechanism, and the patch is the standard fee-on-transfer form.
The migration change is not a fix for a separate bug. With the fee taken from the amount, the old
`10/11` pull would leave about 9% of the balance with the caller while still crediting the full
balance. Pulling the whole balance keeps the economics `migrate()` was written for: the whole v1
balance goes in, and the same balance plus the 10% bonus comes out in v2. On the original token `migrate()` does *not* leave a residual. The fee-on-top takes the rest
of the balance, and after the first `migrate()` the attacker holds 11 raw oldBGLD. The second call
migrates oldBGLD taken out of the oldBGLD/DEBT pool by the same skim trick. So the root cause is the
token's fee-on-top, not the migration's arithmetic. newBGLD (`BlackGold._beforeTokenTransfer`) also charges its fee on top from the
sender. It is not exploited in this PoC and is left unpatched.

**Verified with Foundry.** The patched sources
([patch/src/BlackGold.sol](patch/src/BlackGold.sol),
[patch/src/contracts/BlackGoldMigration.sol](patch/src/contracts/BlackGoldMigration.sol)) are
compiled with the on-chain contracts' exact compiler settings (both reproduce the deployed bytecode),
immutables carried over, and etched over the live token and migration implementation at the fork
block ([patch/runtime/](patch/runtime/)). [test/BGLD_patch.sol](test/BGLD_patch.sol) runs the same
attack against both versions:

```bash
_shared/run_poc.sh 2022-12-BGLD_exp --match-path test/BGLD_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsPools` (control, original code) | PASS: attacker ends with 18,063.36 USDT and 8.7958 WBNB; WBNB/oldBGLD left with 0.0000067 WBNB |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `BEP20: transfer amount exceeds balance`; 0 USDT; both oldBGLD pairs, DODO, the bonus wallet and the migration's v2 unchanged |
| `test_patched_skimLeavesPairReservesIntact` | PASS: donate + `skim` + `sync` leaves the pair's oldBGLD reserve at 208,138,776,461,220 (unchanged); the skimmer gets the surplus minus 10% |
| `test_patched_transferTakesFeeFromAmount` | PASS: a holder can send their whole balance; the recipient gets 90%, 2% is burnt |
| `test_patched_migrateConvertsWholeBalancePlusBonus` | PASS: 21,243,812,854,186 raw v1 in, 23,368,194,139,604 raw v2 out (balance + 10%); v1 balance 0, a second `migrate()` reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed token. "Go to the fix" jumps to the line where the pair's payout fee is
taken from the attacker's credit instead of from the pair.

---

## How to reproduce

The PoC was extracted into a standalone Foundry project (the umbrella
DeFiHackLabs repo does not build as a whole):

```bash
_shared/run_poc.sh 2022-12-BGLD_exp --mt testExploit -vvvvv
```

- RPC: a **BSC archive** endpoint is required (fork block 23,844,529 is from
  Dec 2022). `foundry.toml` uses `https://bsc-mainnet.public.blastapi.io`, which
  serves historical state at that block; most pruned public RPCs fail with
  `missing trie node`.
- The DODO `DVM` and PancakeSwap `pair.swap` flash loans provide all capital;
  no `vm.deal` is needed.

Expected tail ([output.txt:1571-2077](output.txt)):

```
Ran 1 test for test/BGLD_exp.sol:ContractTest
[PASS] testExploit() (gas: 982841)
Logs:
  [End] Attacker USDT balance after exploit: 18063.363736130073638413
  [End] Attacker WBNB balance after exploit: 8.795805412983842275
...
Ran 1 test suite in 34.31s (28.19s CPU time): 1 tests passed, 0 failed, 0 skipped (1 total tests)
```

---

*References: BlockSec analysis — https://twitter.com/BlockSecTeam/status/1602335214356660225 ; tx 0xea108fe94bfc9a71bb3e4dee4a1b0fd47572e6ad6aba8b2155ac44861be628ae.*

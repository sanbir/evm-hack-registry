# Mutual Uniting System (MUS) — a token bonus is booked as ETH paid in, so a deposit and withdraw returns more ETH than it put in

> **Vulnerability classes:** vuln/logic/incorrect-accounting · vuln/logic/reward-calculation
> **Reproduction:** isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). PoC: [test/MUS_exp.sol](test/MUS_exp.sol). The victim is verified on Etherscan as `MUSystem` (solc 0.6.4); the code below is quoted from that source.

---

## Key info

| | |
|---|---|
| **Loss (this PoC)** | **0.400167773791578324 ETH** net over-extraction for one fresh deposit-withdraw cycle — reproduced to the wei. The first sample tx ran 16 such cycles and forwarded **~5.947513 ETH** to the attacker EOA; MUS's standing ETH went from **5.335155071161390070** (parent block) → **13.854604425661360100** (just before the attack tx, inflated by same-block legit deposits) → **0** by the end of the attack block. |
| **Loss (reported)** | **~$36.9k** across the whole campaign (many txs / fresh addresses). This is a *reported* figure; it is **not** cleanly derivable from the 3 sample txs and is not proven by this PoC. |
| **Vulnerable contract** | MUS "Mutual Uniting System" [`0x9bDF81e6066D32764b7E75a1b5577237e06d9364`](https://etherscan.io/address/0x9bDF81e6066D32764b7E75a1b5577237e06d9364) — verified as `MUSystem` (symbol `MUS`, name `Mutual Uniting System`, **14 decimals**). `deposit()` and `withdraw(uint256,uint256,bool)` are the vulnerable functions. |
| **Attacker EOA** | [`0x1a083ADf234a8f67ad65A9B9B616853ACf5998E5`](https://etherscan.io/address/0x1a083ADf234a8f67ad65A9B9B616853ACf5998E5) |
| **Attack contract** | [`0xD1a7A2A3c27962E80E9B6B46D54094F93267e988`](https://etherscan.io/address/0xD1a7A2A3c27962E80E9B6B46D54094F93267e988) (clones 16 fresh minimal-proxy sub-addresses, one deposit-withdraw cycle each) |
| **Attack tx** | [`0xfe28118e48c64b275b587c90da472fc13b8c3dbed9d3cded1e18c1e7a7fc0392`](https://etherscan.io/tx/0xfe28118e48c64b275b587c90da472fc13b8c3dbed9d3cded1e18c1e7a7fc0392) (block **26087602**, idx **138**, 16 cycles). Siblings: `0xaa172fcaa4800b14826daed1a78c9d6dcd8f26ae45ce5f31786d55768b709ec6` (16 cycles), `0x905af4e8cdaf32c183605358c97181e9ad57393bd4ed1d945baf6d6eebe983fe`. |
| **Flash-loan source** | Balancer V2 Vault [`0xBA12222222228d8Ba445958a75a0704d566BF2C8`](https://etherscan.io/address/0xBA12222222228d8Ba445958a75a0704d566BF2C8) — 0-fee WETH flash loan (the real attack contract uses it too). |
| **Chain / block / date** | Ethereum (chainId **1**) / fork **26,087,602** at the **pre-tx-138** state (prestate snapshot) / 2026-09-30 03:27:35 UTC |
| **Compiler** | PoC: solc **0.8.35** (`pragma ^0.8.10`), `evm_version = cancun`. Victim: solc **0.6.4**. |
| **Bug class** | Broken accounting. The early-deposit bonus is granted in tokens, but `deposit()` also adds its ETH value (`bonusAmount`) to the depositor's **paid-in ETH**. The first-deposit refund and the same-pack exit are both computed from that inflated figure, so together they return the deposit **plus the bonus**. |

---

## TL;DR

1. MUS sells tokens in numbered "packs". A deposit in the first day of a pack earns a **0.75% bonus in tokens**, 0.50% on the second day and 0.25% on the third.
2. `deposit()` turns those bonus tokens into an ETH value, `bonusAmount`, and adds it to what the depositor is recorded as having paid: `UserFirstAmt` and `UserAmtDepositCurrentPackTRUE` both become `D + bonusAmount`. No such ETH came in.
3. Two refunds are computed from those books. A first deposit immediately gets back 60% of `UserFirstAmt` (`R`). A depositor who leaves in the same pack gets back the rest of `UserAmtDepositCurrentPackTRUE` (`W`). Together `R + W = D + bonusAmount`.
4. Exact cycle-1 numbers (reproduced to the wei): `D = 53.355703172210117028`, `R = 32.253522567601017211`, `W = 21.502348378400678141`, so `R + W = 53.755870946001695352 > D` and **net = 0.400167773791578324 ETH**, exactly `bonusAmount`, the third value of the `Deposit` event ([output.txt:1574](output.txt)).
5. The attacker repeated it from many fresh CREATE'd sub-addresses (16 per tx) and recycled the deposit capital through a **Balancer V2 flash loan** (0 fee). A fresh address avoids the 5% re-entry penalty that `deposit()` charges an address that already withdrew in the current pack. This PoC reproduces **one** cycle; `[PASS] testExploit() (gas: 510205)` ([output.txt:1537](output.txt)).

---

## Background

MUS ("Mutual Uniting System") is an ETH "pack" matrix at `0x9bDF…9364`. Each pack offers a fixed amount of MUS tokens at a sellout price; when it sells out, the next pack opens at a higher price. A depositor's first deposit is partly returned at once (60%), and a depositor who changes their mind in the same pack can return the tokens and get the rest of the deposit back.

Both rules are fair as long as the recorded deposit equals the ETH paid. The early-deposit bonus breaks that: it is meant as extra tokens, but it is also written into the deposit record.

Pack 22 opened in the attack block, so the attack deposit got the first-day rate of 0.75%.

---

## The vulnerable code

From the verified `MUSystem` source, `deposit()`, shortened:

```solidity
if (d.userAmt >= 100*1 finney) {
    if (now <= (d.currentPackStartDate + 1*1 days)) {
        d.bonus = d.userTokenObtain*75/10000 + 1;                   // 0.75% bonus, in tokens
    } else { /* 0.50% on day two, 0.25% on day three */ }
}
...
if (d.bonus > 0) {
    d.userTokenObtain = d.userTokenObtain.add(d.bonus);
    ...
    d.bonusAmount = d.bonus*d.currentPackTokenPriceSellout;         // the same bonus, valued in ETH
}
if (d.userBuyTokenPackNum == 0) {                                   // first deposit ever
    d.userFirstAmt = d.userAmt.add(d.bonusAmount);                  // ⚠️ bonus counted as ETH paid
    d.amtForfirstRefund = d.userFirstAmt*6/10;                      // R = 60% of (D + bonus)
    d.amtToSend = d.amtToSend.add(d.amtForfirstRefund);
}
...
d.userAmtToStore = d.userAmt.add(d.bonusAmount);                    // ⚠️ and again in the refundable deposit
d.userAmtDepositCurrentPackTRUE = d.userAmtDepositCurrentPackTRUE.add(d.userAmtToStore);
...
emit Deposit(d.useraddress, d.userAmtToStore, d.amtForfirstRefund, d.bonusAmount, ...);
```

`withdraw()` then treats `UserAmtDepositCurrentPackTRUE` as the refundable deposit of a same-pack exit:

```solidity
w.withdrawAmtToCurrentPack = users[w.useraddress].UserAmtDepositCurrentPackTRUE;  // D + bonus
```

What one cycle does with it ([output.txt:1572](output.txt)–[output.txt:1600](output.txt)):

```solidity
// deposit{value: D}()  — D = 53.355703172210117028 ETH
//   Deposit(caller,
//           53.755870946001695352,   // userAmtToStore    = D + bonusAmount
//           32.253522567601017211,   // amtForfirstRefund = 60% of it  (R)
//           0.400167773791578324,    // bonusAmount
//           0, 0,
//           42.30081125747694 MUS,   // tokens, bonus included (14 decimals)
//           ...)
//   --> sends R = 32.253522567601017211 ETH back to the caller            // [output.txt:1575]
//
// withdraw(0, minted, true)  — returns all 42.30 MUS in the same pack
//   --> sends W = 21.502348378400678141 ETH to the caller                 // [output.txt:1600]
//
// R + W = 53.755870946001695352 = D + bonusAmount
```

---

## Root cause

**A token bonus is recorded as ETH paid in.** `bonusAmount` is added to `UserFirstAmt` and to `UserAmtDepositCurrentPackTRUE`, the two figures every refund is computed from. Each refund is correct on its own; both start from a deposit that is 0.75% too large. The surplus is paid from ETH other depositors put in.

What is *not* the cause:

- **Missing access control.** `deposit()` and `withdraw()` are meant to be public.
- **A bonus paid twice.** The instant refund `R` is a refund of the caller's own deposit, not the bonus. The bonus leaves the contract once, as ETH, although it should have stayed tokens.
- **The flash loan and the 16-way fan-out.** They only scale it.

---

## Preconditions

- **A pack in its first three days.** After that only an address that has deposited in at least four packs in a row still gets a bonus (1%), booked the same way. Pack 22 opened in block 26087602, the attack block. At the parent block the same `deposit{value: D}()` **reverts**.
- **A deposit of at least 0.1 ETH**, below the 250 ETH limit and within what the pack still sells.
- **ETH in the contract to pay the surplus.** MUS held `5.335155071161390070` ETH at 26087601 and `13.854604425661360100` ETH at the pre-attack state (idx 138 of block 26087602), after deposits earlier in the same block.
- **Fresh depositor addresses** to repeat it at full profit: an address that already withdrew in the current pack pays a 5% penalty on its next deposit, more than the 0.75% bonus.
- **Recyclable deposit capital.** `D ≈ 53.36 ETH` per cycle, flash-borrowed from Balancer V2 (0 fee) and repaid in the same tx.

---

## Attack walkthrough

Fork block **26087602** at the **pre-tx-138** state (the `prestateTracer` snapshot in `anvil_state.json`, which already contains the funded round — see *How to reproduce*). Trace: [output.txt](output.txt).

1. **Fork the pre-attack state.** `createSelectFork(…, 26087602)` loads the pre-attack snapshot; the attacker's balance is zeroed by the harness so the leftover is pure profit ([output.txt:1545](output.txt), [output.txt:1552](output.txt)).
2. **Flash-borrow the capital.** `Balancer Vault.flashLoan(this, [WETH], [53.355703172210117028], "")` ([output.txt:1553](output.txt)); inside `receiveFlashLoan` ([output.txt:1564](output.txt)) the PoC unwraps WETH → `53.355703172210117028` ETH ([output.txt:1565](output.txt)–[output.txt:1566](output.txt)).
3. **Deposit (bonus booked as paid-in ETH).** `MUS.deposit{value: 53.355703172210117028}()` ([output.txt:1572](output.txt)). MUS mints the caller `42.30081125747694` MUS ([output.txt:1573](output.txt)), logs `Deposit(userAmtToStore=53.755…, amtForfirstRefund=32.253…, bonusAmount=0.400167773791578324, …, 42.30… MUS)` ([output.txt:1574](output.txt)), and **sends `R = 32.253522567601017211` ETH back to the caller**, 60% of the booked amount ([output.txt:1575](output.txt)).
4. **Read the minted allocation.** `MUS.balanceOf(this) = 42.30081125747694 MUS` ([output.txt:1595](output.txt)–[output.txt:1596](output.txt)).
5. **Withdraw (the rest of the booked deposit).** `MUS.withdraw(0, 42.30081125747694e14, true)` ([output.txt:1597](output.txt)) burns the allocation and **CALLs `W = 21.502348378400678141` ETH to the caller** ([output.txt:1600](output.txt)).
6. **Over-extraction confirmed.** `R + W = 53.755870946001695352 > D = 53.355703172210117028`. The PoC asserts the per-cycle net `assertApproxEqRel(0.400167773791578324, 0.400167773791578324, 2%)` ([output.txt:1618](output.txt)) and `assertGt(R+W, D)` ([output.txt:1620](output.txt)).
7. **Repay the flash loan.** Rewrap `53.355703172210117028` ETH → WETH ([output.txt:1622](output.txt)) and transfer it back to the Vault; `FlashLoan` fee is `0` ([output.txt:1627](output.txt), [output.txt:1636](output.txt)).
8. **Result.** Leftover balance = **net ETH extracted = 0.400167773791578324** ([output.txt:1638](output.txt)). `[PASS] testExploit() (gas: 510205)` ([output.txt:1537](output.txt)); `Suite result: ok. 1 passed; 0 failed; 0 skipped` ([output.txt:1642](output.txt)).

The real attacker repeated steps 3–5 sixteen times from sixteen fresh proxies in one tx (deposit amounts shrinking as the pool drains), forwarding ~5.947513 ETH to the EOA; this PoC reproduces the first cycle exactly.

---

## Diagrams

```mermaid
sequenceDiagram
    participant A as Attacker (fresh address)
    participant V as Balancer Vault
    participant M as MUSystem (pack 22, first day)
    A->>V: flashLoan 53.3557 WETH zero fee
    V-->>A: send 53.3557 WETH then call receiveFlashLoan
    A->>A: unwrap WETH to 53.3557 ETH
    A->>M: deposit value 53.3557 ETH
    Note over M: books D + bonus = 53.7559 ETH as paid in
    M-->>A: refund R = 32.2535 ETH, 60% of the booked amount
    M-->>A: 42.3008 MUS, 0.75% bonus included
    A->>M: withdraw the 42.3008 MUS
    M-->>A: pay W = 21.5023 ETH, the rest of the booked amount
    Note over A,M: R + W = 53.7559 ETH is more than D = 53.3557 ETH
    A->>V: rewrap and repay 53.3557 WETH
    Note over A: net kept = 0.400167773791578324 ETH per cycle
```

```mermaid
flowchart TD
    D["Deposit D = 53.3557 ETH on the first day of pack 22"] --> BT["0.75% bonus tokens, worth 0.4002 ETH"]
    BT --> BOOK["Bonus value added to paid-in ETH: 53.7559 ETH booked"]
    BOOK --> R["First-deposit refund R = 60% = 32.2535 ETH"]
    BOOK --> W["Same-pack exit W = the rest = 21.5023 ETH"]
    R --> SUM["R + W = 53.7559 ETH, 0.4002 ETH more than was paid"]
    W --> SUM
    SUM --> LOOP["Repeat from fresh addresses until the pool is empty"]
```

---

## Remediation

- **Keep the bonus out of the deposit record.** Add only `msg.value` (net of penalty and overload) to `UserFirstAmt` and `UserAmtDepositCurrentPackTRUE`. The bonus is tokens, so it belongs only in the token balance.
- **Do not refund bonus tokens in ETH in the same pack.** Lock them until the pack moves on, or take them back on a same-pack exit.
- **Enforce a payout invariant.** The refunds of one deposit must never exceed the ETH that deposit brought in: check `R + W <= D`.
- **Test the round trip.** A test that deposits, withdraws in the same pack and asserts the caller is not richer would have caught this.

---

## Fix

**Book only the ETH paid as refundable deposit and lock the early-deposit bonus until the pack moves on.**
`deposit()` no longer adds the early-deposit bonus (`bonusAmount`, the bonus tokens priced at the
pack's sellout price) to the ETH it books as the caller's refundable deposit (`userAmtToStore` →
`UserAmtDepositCurrentPackTRUE`) or to the first-deposit refund base (`UserFirstAmt`). It no longer
pays bonus tokens out in ETH when the pack runs short of tokens, and it records the bonus tokens it
grants as locked for the current pack. `withdraw()` cannot redeem locked bonus tokens until
`CurrentPackNumber` moves on. The storage layout is unchanged (one mapping appended after the last
state variable) and so is the external interface.

```diff
         if(d.bonus>0){
             d.userTokenObtain=d.userTokenObtain.add(d.bonus);
             if(d.userTokenObtain>d.availableTokens){
-                d.userAmtOverloadToSend=d.currentPackTokenPriceSellout*(d.userTokenObtain-d.availableTokens);
-                d.bonusAmountRefunded=d.userAmtOverloadToSend;
+                d.bonus=d.bonus.sub(d.userTokenObtain-d.availableTokens); // FIX: drop bonus tokens the pack no longer has; never pay them out in ETH
                 d.userTokenObtain=d.availableTokens;
-                d.amtToSend=d.amtToSend.add(d.userAmtOverloadToSend);
-                d.bonus=0;
-            }else{
-                d.bonusAmount=d.bonus*d.currentPackTokenPriceSellout;
             }
+            d.bonusAmount=d.bonus*d.currentPackTokenPriceSellout;
         }
         if(d.userBuyTokenPackNum==0){
             d.userContinued=1;
             d.userBuyFirstDate=now;
-            d.userFirstAmt=d.userAmt.add(d.bonusAmount);
+            d.userFirstAmt=d.userAmt; // FIX: the bonus is tokens, not ETH paid in: keep it out of the first-deposit refund base
 ...
-        d.userAmtToStore=d.userAmt.add(d.bonusAmount);
+        d.userAmtToStore=d.userAmt; // FIX: book only the ETH actually paid as the refundable deposit
 ...
         user.UserAmtDepositCurrentPackTRUE=d.userAmtDepositCurrentPackTRUE;
+        UserBonusTokensCurrentPack[d.useraddress]=(d.userBuyTokenPackNum==d.currentPackNumber&&d.userBuyDate>=d.currentPackStartDate?UserBonusTokensCurrentPack[d.useraddress]:0).add(d.bonus); // FIX: bonus tokens stay locked until the pack moves on
 ...
     function withdraw(uint WithdrawAmount,uint WithdrawTokens,bool AllowToUseDisparity)public{
         require(WithdrawTokens>0||WithdrawAmount>0);
-        require(WithdrawTokens<=balances[msg.sender]);
+        require(WithdrawTokens<=balances[msg.sender].sub(lockedBonusTokens(msg.sender)),"MUS: bonus tokens locked until next pack"); // FIX
 ...
-        w.userAvailableAmount=(balances[w.useraddress]-(w.withdrawAmtToCurrentPack/w.currentPackTokenPriceSellout))*w.currentPackTokenPriceBuyout+w.withdrawAmtToCurrentPack;
+        w.userAvailableAmount=(balances[w.useraddress].sub(lockedBonusTokens(w.useraddress))-(w.withdrawAmtToCurrentPack/w.currentPackTokenPriceSellout))*w.currentPackTokenPriceBuyout+w.withdrawAmtToCurrentPack;
 ...
+    // FIX: early-deposit bonus tokens granted in the current pack (appended state; layout unchanged)
+    mapping (address => uint) private UserBonusTokensCurrentPack;
+
+    function lockedBonusTokens(address _user)internal view returns(uint){
+        if(users[_user].UserBuyTokenPackNum==CurrentPackNumber&&users[_user].UserBuyDate>=CurrentPackStartDate){
+            return UserBonusTokensCurrentPack[_user];
+        }
+        return 0;
+    }
```

**Why it stops the exploit.** The verified `MUSystem` source shows where the 0.4 ETH comes from.
Pack 22 started in the attack block, so a deposit in its first day earns a 0.75% bonus in tokens
(`d.bonus=d.userTokenObtain*75/10000+1`). The original `deposit()` then booked that bonus as if it
were ETH paid in: `bonusAmount` (0.400167773791578324 ETH, the third value of the `Deposit` event)
was added to `UserFirstAmt` and to `UserAmtDepositCurrentPackTRUE`. The 60% first-deposit refund
(R = 32.253522567601017211 ETH) is 60% of D + bonus, and the same-pack exit in `withdraw()` refunds
the rest of `UserAmtDepositCurrentPackTRUE` at the sellout price (W = 21.502348378400678141 ETH), so
R + W = D + `bonusAmount`. With the fix the books hold only the 53.355703172210117028 ETH actually
paid, and the bonus tokens are locked. The exploit's `withdraw(0, minted, true)` asks for its whole
balance, bonus included, so it reverts with `MUS: bonus tokens locked until next pack`. The revert
unwinds the deposit and the flash loan, and MUS keeps its 13.854604425661360100 ETH. A depositor who
redeems only the tokens it paid for gets its deposit back (10 ETH in, 10.000000000000006801 ETH out
in the functionality test; the 6,801 wei is one token of the existing round-up in
`userTokenObtain`, worth one token at the buyout price). The bonus tokens stay in its balance.

**Provenance.** No post-mortem, fix commit or patched redeploy of MUSystem was found. SlowMist's
alert ([x.com/SlowMist_Team](https://x.com/SlowMist_Team/status/2105167166639407447)) names the cause
only as a deposit/withdraw flaw that let fresh addresses take out ETH without limits. The patch is
ours, derived from the verified source. It removes the cause instead of capping this one cycle. It
also fixes the "overload" branch of `deposit()`: when the pack has fewer tokens left than tokens plus
bonus, the original refunded the missing bonus tokens in ETH (`bonusAmountRefunded`), which is the
same bonus-as-ETH payout; the patch grants only the bonus tokens the pack still has. The
verified source recompiles to the deployed bytecode. Fresh addresses avoid the 5% re-entry penalty (`d.p`, line 373)
that `deposit()` applies to an address that already withdrew in the current pack.

**Verified with Foundry.** The patched source ([patch/src/MUSystem.sol](patch/src/MUSystem.sol)) is
compiled with the on-chain contract's exact compiler settings and etched over the live MUSystem at
the fork state ([patch/runtime/](patch/runtime/0x9bdf81e6066d32764b7e75a1b5577237e06d9364.hex)).
[test/MUS_patch.sol](test/MUS_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2026-09-MUS_exp --match-path test/MUS_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_cycleDrainsPool` (control, original code) | PASS: attacker nets 0.400167773791578324 ETH; MUS loses the same amount |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `MUS: bonus tokens locked until next pack`; MUS keeps 13.854604425661360100 ETH; attacker keeps 0 ETH and 0 MUS |
| `test_patched_samePackExitReturnsOnlyWhatWasPaid` (functionality) | PASS: a 10 ETH depositor still gets its bonus tokens and a 6 ETH first refund (60% of the ETH paid); redeeming its paid tokens returns 10.000000000000006801 ETH in total; the 5,901,794,145,421 bonus token units stay in its balance |
| `test_patched_bonusUnlocksInNextPack` (functionality) | PASS: the same depositor's whole balance, bonus included, is redeemable once `CurrentPackNumber` moves on. A real pack sell-out cannot be replayed on this snapshot, because the prestate snapshot lacks storage slots the pack transition reads, so the test moves the pack counter directly |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `MUSystem`. "Go to the fix" jumps to the `withdraw()` check that
refuses the locked bonus tokens.

---

## How to reproduce

Fully offline, from the committed `anvil_state.json` (anvil `--load-state`, no RPC):

```bash
_shared/run-poc/run_poc.sh 2026-09-MUS_exp -vvvvv
```

Expected tail:

```
[PASS] testExploit() (gas: 510205)
  Attacker Before exploit ETH Balance: 0.000000000000000000
  net ETH extracted (one cycle): 0.400167773791578324
  Attacker After exploit ETH Balance: 0.400167773791578324
Suite result: ok. 1 passed; 0 failed; 0 skipped
```

**Why the offline state is a prestate snapshot, not a literal fork-at-tx.** The exploit is profitable only against the round as it stood right before the attack tx (idx 138 of block 26087602), which earlier same-block deposits funded. Foundry's `createSelectFork(url, FORK_AT_TX)` would have to replay every earlier transaction in that block, which includes EIP-4844 **blob transactions** that this revm build rejects (`blob gas price (7011916170825372) is greater than max fee per blob gas (1000000000)` — the block's `excessBlobGas = 182713466` makes revm compute a ~7e15 wei blob base fee). So a literal fork-at-tx is not reproducible here. Instead `anvil_state.json` is the **exact pre-tx-138 state** captured with `debug_traceTransaction(FORK_AT_TX, {tracer:"prestateTracer"})` — it already contains the funded round (`MUS = 13.854604425661360100 ETH`, 287 storage slots) with no blob replay. Forking that state at block 26087602 and running one fresh-address cycle reproduces real cycle 1 to the wei. This is a faithful replay of the real pre-attack state, **not** a hand-primed reconstruction. A plain archive fork of the parent 26087601 would not reproduce it — `deposit()` reverts and a single cycle nets a loss there.

**Honesty caveats.** (a) The PoC proves **one** cycle; the real first tx ran 16, and the `~$36.9k` campaign total is a *reported* figure across many txs, not derivable from the samples or proven here. (b) The reproduced, exact figure is the **per-cycle net of 0.400167773791578324 ETH**. (d) The deposit capital is a Balancer flash loan — faithful to the real attack contract, which also flash-borrows it.

*Reference: on-chain attack tx [`0xfe28118e…fc0392`](https://etherscan.io/tx/0xfe28118e48c64b275b587c90da472fc13b8c3dbed9d3cded1e18c1e7a7fc0392); DeFiHackLabs entry [2026-09 MUS](https://github.com/SunWeb3Sec/DeFiHackLabs) (`src/test/2026-09/MUS_exp.sol`). No detailed incident writeup was found.*

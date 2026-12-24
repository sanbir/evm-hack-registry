# Rari Capital / Fei Protocol Fuse Exploit — Reentrancy in `borrow()`: ETH Sent Before the Debt Is Recorded

> **Vulnerability classes:** vuln/reentrancy/cross-contract · vuln/logic/incorrect-order-of-operations

> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at [this project folder](.).
> Full verbose trace: [output.txt](output.txt). Vulnerable source: `CToken.borrowFresh()` and
> `CEther.doTransferOut()`, both bundled in
> [sources/CEtherDelegator_26267e/CEtherDelegator.sol](sources/CEtherDelegator_26267e/CEtherDelegator.sol).
> The function re-entered is `exitMarket()` in
> [sources/Comptroller_E16DB3/Comptroller.sol](sources/Comptroller_E16DB3/Comptroller.sol).
> Both files are verified-source JSON bundles; line numbers below refer to the Solidity file inside.

---

## Key info

| | |
|---|---|
| **Loss** | ~**$80M** total across the exploited Fuse pools (documented industry figure for the Apr 30 2022 Rari/Fei incident). This PoC isolates the **Pool 127** leg, in which **1,977 ETH** (~**$5.6M** at the ~\$2,836 per ETH implied by the pool's own oracle) is borrowed and the collateral behind it is taken back. |
| **Vulnerable contract** | `CEtherDelegate`, the implementation behind the fETH-127 market — [`0xd77E28a1b9a9cFe1fc2EEE70E391C05d25853cbF`](https://etherscan.io/address/0xd77E28a1b9a9cFe1fc2EEE70E391C05d25853cbF#code). `borrowFresh()` sends the ETH before it writes the borrower's debt. |
| **Function re-entered** | `exitMarket()` on the Pool 127 Comptroller (Unitroller) — [`0x3f2D1BC6D02522dbcdb216b2e75eDDdAFE04B16F`](https://etherscan.io/address/0x3f2D1BC6D02522dbcdb216b2e75eDDdAFE04B16F#code). It has no reentrancy guard. |
| **Markets** | fETH-127 [`0x26267e41CeCa7C8E0f143554Af707336f27Fa051`](https://etherscan.io/address/0x26267e41CeCa7C8E0f143554Af707336f27Fa051) (drained of 1,977 of its 1,977.58 ETH) and fUSDC-127 [`0xEbE0d1cb6A0b8569929e062d67bfbC07608f0A47`](https://etherscan.io/address/0xEbE0d1cb6A0b8569929e062d67bfbC07608f0A47) (holds the collateral, then gives it back). |
| **Flash-loan source** | Balancer Vault — [`0xBA12222222228d8Ba445958a75a0704d566BF2C8`](https://etherscan.io/address/0xBA12222222228d8Ba445958a75a0704d566BF2C8) (150,000,000 USDC, zero-fee). |
| **Attacker (PoC)** | Attack contract (the Foundry test) [`0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496`](https://etherscan.io/address/0x7FA9385bE102ac3EAc297483Dd6233D62b3e1496) — see [output.txt:1585](output.txt). The original on-chain attacker EOA/tx for the Apr 30 2022 incident is documented publicly; this PoC is a self-contained reproduction and does not embed it. |
| **Attack tx / block / date** | Ethereum mainnet / block **14,684,813** / **Apr 30, 2022** ([output.txt:1576](output.txt)). |
| **Chain** | Ethereum mainnet. |
| **Compiler / optimizer** | Verified sources compiled with **Solidity v0.5.17** (`+commit.d19bba13`), **optimizer enabled, 200 runs**, deployed as delegate-call proxies (Unitroller → Comptroller impl `0xe16db3…`; fUSDC → CErc20Delegate `0x67Db14…`; fETH → CEtherDelegate `0xd77E28…`). The PoC itself is compiled with **solc 0.8.34** ([output.txt:1](output.txt)). |
| **Bug class** | **Cross-contract reentrancy** — an ETH transfer hands control to the borrower while the debt is still unrecorded, and the borrower uses that moment to release its collateral through a different contract. |

---

## TL;DR

Rari **Fuse**, a fork of Compound, sent borrowed ETH to the borrower before it recorded the debt. During that transfer the borrower's contract got control, called `exitMarket()` to release its collateral, and kept both the ETH and the collateral.

1. **Flash-borrow 150,000,000 USDC** from the Balancer Vault at **zero fee** ([output.txt:1585](output.txt), `getFlashLoanFeePercentage() → 0` at [output.txt:1590-1591](output.txt)).
2. **Supply 15,000,000 USDC** to fUSDC-127 and call `enterMarkets([fUSDC])` to post it as collateral ([output.txt:1649](output.txt), [output.txt:1840](output.txt)). This is real collateral, priced correctly at about 5,289 ETH before the collateral factor.
3. **Borrow 1,977 ETH** from fETH-127 ([output.txt:1871](output.txt)). `borrowAllowed` approves it, and rightly so: at this point the loan is well covered.
4. **`borrowFresh()` sends the ETH first.** `doTransferOut()` uses `call` with all remaining gas, so the attacker's `receive()` runs before the debt is written ([output.txt:2252](output.txt)).
5. **Inside `receive()`, call `exitMarket(fUSDC)`** ([output.txt:2262](output.txt)). The Comptroller asks fETH-127 what the attacker owes and gets **0** ([output.txt:2460-2461](output.txt)). With no visible debt it removes the USDC from the collateral set and returns success ([output.txt:2513-2519](output.txt)).
6. **Only now is the debt written.** `borrowFresh()` resumes, stores 1,977 ETH of debt and emits `Borrow` ([output.txt:2522](output.txt)). Nothing backs it any more.
7. **Redeem the 15M USDC** ([output.txt:2596](output.txt)). fUSDC is no longer collateral, so `redeemAllowed` skips the liquidity check ([output.txt:2624](output.txt)). Then **repay the 150M USDC flash loan** ([output.txt:2705](output.txt)).

The attacker walks away with **1,977 ETH**, about **$5.6M**, and leaves behind a debt of the same size with no collateral. The same technique was used against several other Fuse pools that day, for ~$80M in total.

---

## Background — what Rari Fuse does

Rari Capital (later merged into **Fei Protocol**) ran **Fuse**: a set of isolated, user-creatable lending pools built on the Compound v2 codebase. Each pool is a `Comptroller` (behind a `Unitroller` proxy) plus a set of **cToken** markets (`CErc20Delegate` for ERC20s, `CEtherDelegate` for native ETH).

The two kinds of contract split the bookkeeping:

- **Each market stores its own debts.** What an account owes in ETH is `accountBorrows[account]` inside fETH-127.
- **The Comptroller stores which markets count as collateral** for an account. To decide whether an action is safe, it calls `getAccountSnapshot(account)` on every market the account has entered and compares total collateral with total debt.

So the Comptroller's decision is only as good as what each market reports at that moment. If a market has paid out a loan but not yet written it down, the Comptroller sees an account with no debt.

Fuse already had some protection. After an earlier attack on another Compound fork, Rari added a pool-wide lock: every market function marked `nonReentrant(false)` also locks the Comptroller, so a borrower cannot enter *another market* during a transfer. The source comment says it "prevents pool-wide/cross-asset reentrancy exploits like AMP on Cream". The lock is only checked by market functions. `exitMarket()` belongs to the Comptroller, is called directly by users, and never looks at it.

On-chain values observed in the trace for Pool 127 (block 14,684,813):

| Parameter | Value | Source |
|---|---|---|
| fETH-127 ETH cash (before) | `1,977,579,153,781,557,429,247` wei = **1,977.58 ETH** | [output.txt:1888](output.txt) |
| fETH-127 ETH cash (after) | **0.58 ETH** (logged as `0`, whole ETH only) | [output.txt:1569](output.txt) |
| Borrow amount | `1,977,000,000,000,000,000,000` wei = **1,977 ETH** | [output.txt:2522](output.txt) |
| Mint into fUSDC-127 | `15,000,000,000,000` = **15,000,000 USDC** (6 dp) | [output.txt:1649](output.txt) |
| fUSDC minted (`mintTokens`) | `73,052,983,984,028` | [output.txt:1768](output.txt) |
| Balancer flash loan / fee | **150,000,000 USDC** / **0** | [output.txt:1585-1591](output.txt) |
| Chainlink USDC/ETH answer | `352,606,520,000,000` (18 dp) = **0.0003526 ETH per USDC**, so ETH ≈ \$2,836 | [output.txt:2098](output.txt) |
| Oracle price of USDC | `352,606,520,000,000,000,000,000,000` (scaled by 1e30, because USDC has 6 decimals) | [output.txt:2104-2107](output.txt) |
| Oracle price of ETH | `1,000,000,000,000,000,000` = **1 ETH** | [output.txt:1949-1951](output.txt) |
| Attacker's ETH debt, as reported **inside** `receive()` | **0** | [output.txt:2460-2461](output.txt) |
| Attacker's ETH debt after `borrow()` finishes | **1,977 ETH** | [output.txt:2522](output.txt) |

Fuse prices everything in ETH, not dollars. The collateral is worth 15,000,000 × 0.0003526 ≈ **5,289 ETH**, so any collateral factor above about 37.4% covers a 1,977 ETH loan. The oracle worked correctly throughout.

---

## The vulnerable code

### 1. `borrowFresh()` pays out before it records the debt (the root cause)

```solidity
function borrowFresh(address payable borrower, uint borrowAmount) internal returns (uint) {
    /* Fail if borrow not allowed */
    uint allowed = comptroller.borrowAllowed(address(this), borrower, borrowAmount);
    ...
    /////////////////////////
    // EFFECTS & INTERACTIONS
    // (No safe failures beyond this point)

    doTransferOut(borrower, borrowAmount);                          // ← the borrower's code runs here

    /* We write the previously calculated values into storage */
    accountBorrows[borrower].principal = vars.accountBorrowsNew;    // ← the debt is recorded only now
    accountBorrows[borrower].interestIndex = borrowIndex;
    totalBorrows = vars.totalBorrowsNew;

    emit Borrow(borrower, borrowAmount, vars.accountBorrowsNew, vars.totalBorrowsNew);
    return uint(Error.NO_ERROR);
}
```
([CToken.sol#L755-L827](sources/CEtherDelegator_26267e/CEtherDelegator.sol): transfer at L812, debt at L815-L817)

The order is inherited from Compound v2. There it is harmless for most assets, because a plain ERC-20 transfer does not call the recipient.

### 2. The ETH transfer gives the borrower full control

```solidity
function doTransferOut(address payable to, uint amount) internal {
    // Send the Ether and revert on failure
    (bool success, ) = to.call.value(amount)("");
    require(success, "doTransferOut failed");
}
```
([CEther.sol#L136-L140](sources/CEtherDelegator_26267e/CEtherDelegator.sol))

Compound's original `CEther` uses `to.transfer(amount)`, which passes 2,300 gas: enough to receive ETH, not enough to call the Comptroller. Fuse replaced it with `call`, which passes everything. That turned an unusual ordering into an exploitable one.

### 3. `exitMarket()` is open during the transfer

```solidity
function exitMarket(address cTokenAddress) external returns (uint) {      // ← no reentrancy guard
    CToken cToken = CToken(cTokenAddress);
    (uint oErr, uint tokensHeld, uint amountOwed, ) = cToken.getAccountSnapshot(msg.sender);
    require(oErr == 0, "exitMarket: getAccountSnapshot failed");

    /* Fail if the sender has a borrow balance */
    if (amountOwed != 0) { ... }          // debt in fUSDC only: 0

    /* Fail if the sender is not permitted to redeem all of their tokens */
    uint allowed = redeemAllowedInternal(cTokenAddress, msg.sender, tokensHeld);
    if (allowed != 0) { ... }             // total debt across markets: also reads 0

    ...
    delete marketToExit.accountMembership[msg.sender];                    // ← the collateral is released
```
([Comptroller.sol#L172-L230](sources/Comptroller_E16DB3/Comptroller.sol))

`redeemAllowedInternal` adds up what the account owes in every market it has entered. fETH-127 is one of them, and it reports the old value: zero.

### 4. After that, redeeming needs no check at all

```solidity
/* If the redeemer is not 'in' the market, then we can bypass the liquidity check */
if (!markets[cToken].accountMembership[redeemer]) {
    return uint(Error.NO_ERROR);
}
```
([Comptroller.sol#L334-L337](sources/Comptroller_E16DB3/Comptroller.sol))

This shortcut is correct on its own: tokens that are not collateral may leave freely. It means that once `exitMarket()` has been fooled, the later redemption goes through even though the 1,977 ETH debt is on the books by then.

---

## Root cause — why it was possible

`borrowFresh()` breaks the Checks-Effects-Interactions rule. It checks the borrower, **interacts** by sending ETH, and only then writes the **effect**, the debt. Between those two steps the pool has paid out 1,977 ETH and has no record of it.

Three things had to be true together:

1. **The debt is written after the transfer.** This is the bug. With the writes above `doTransferOut()`, everything below fails.
2. **The transfer runs the borrower's code.** ETH sent with `call` and full gas does this. A `transfer()` with 2,300 gas would not.
3. **A function that trusts the debt record stays open.** Fuse's locks covered the markets but not `exitMarket()` on the Comptroller. [CertiK's analysis](https://www.certik.com/resources/blog/revisiting-fei-protocol-incident) makes the same point about the earlier reentrancy fix.

Each contract looks reasonable alone. The Comptroller asks the right question and the market answers it honestly from storage. The flaw is that storage is out of date for the length of one external call, and the attacker chooses what happens during that call.

---

## Preconditions

- A Fuse pool whose ETH market runs this version of `CEtherDelegate`, with ETH available to borrow. fETH-127 held 1,977.58 ETH.
- A second market in the same pool whose asset can serve as collateral (USDC here).
- Enough collateral for a properly covered loan, for the length of one transaction. A flash loan supplies it: Balancer lent 150M USDC at 0 fee ([output.txt:1590-1591](output.txt)).
- A borrower that is a contract, with a `receive()` function that calls `exitMarket()` ([Rari_exp.sol](test/Rari_exp.sol)).

No price manipulation and no special permission are needed.

---

## Attack walkthrough (with on-chain numbers from the trace)

USDC has 6 decimals, ETH has 18. "Debt on the books" is what fETH-127 reports for the attacker at that moment.

| # | Step | Attacker USDC | USDC posted as collateral | Attacker ETH | Debt on the books | Trace ref |
|---|------|--------------:|--------------------------:|-------------:|------------------:|-----------|
| 0 | **Initial state.** The PoC sends its own test ETH to a burn address so it starts with 0. | 0 | 0 | 0 | 0 | [output.txt:1564-1565](output.txt) |
| 1 | **Flash-loan 150,000,000 USDC** from Balancer, fee 0. | 150,000,000 | 0 | 0 | 0 | [output.txt:1585](output.txt), [output.txt:1605](output.txt) |
| 2 | **`fusdc_127.mint(15,000,000 USDC)`**, then **`enterMarkets([fUSDC])`**. The attacker receives `73,052,983,984,028` fUSDC. | 135,000,000 | 15,000,000 | 0 | 0 | [output.txt:1649](output.txt), [output.txt:1768](output.txt), [output.txt:1840](output.txt) |
| 3 | **`fETH_127.borrow(1,977 ether)`** calls `borrowAllowed`. Collateral of ~5,289 ETH before the collateral factor covers 1,977 ETH, so it returns 0 (allowed). | 135,000,000 | 15,000,000 | 0 | 0 | [output.txt:1871](output.txt), [output.txt:1900](output.txt) |
| 4 | **`doTransferOut` sends 1,977 ETH** and the attacker's `receive()` starts. | 135,000,000 | 15,000,000 | **1,977** | **0** ⚠️ | [output.txt:2252](output.txt) |
| 5 | **`exitMarket(fUSDC)` from inside `receive()`.** The Comptroller reads the fETH debt, gets 0, emits `MarketExited` and returns 0 (success). | 135,000,000 | **0** (still deposited, no longer collateral) | 1,977 | **0** ⚠️ | [output.txt:2262](output.txt), [output.txt:2460-2461](output.txt), [output.txt:2513-2519](output.txt) |
| 6 | **`borrowFresh` resumes**, writes the debt and emits `Borrow`. | 135,000,000 | 0 | 1,977 | **1,977 ETH**, unbacked | [output.txt:2522](output.txt) |
| 7 | **`fusdc_127.redeemUnderlying(15,000,000 USDC)`**. `redeemAllowed` returns early because fUSDC is not collateral. | 150,000,000 | 0 | 1,977 | 1,977 ETH | [output.txt:2596](output.txt), [output.txt:2624](output.txt), [output.txt:2667](output.txt) |
| 8 | **Return 150,000,000 USDC** to Balancer. | 0 | 0 | 1,977 | 1,977 ETH | [output.txt:2705](output.txt) |

The redemption happens after `borrow()` has finished, not inside `receive()`. It has to: `redeemUnderlying` is a market function, so the pool-wide lock would reject it during the borrow. `exitMarket()` is the one step that needs the stale debt, and the one step the lock does not cover.

### Profit / loss accounting (Pool 127 leg)

| Item | Amount |
|---|---:|
| ETH gained | **+1,977 ETH** ([output.txt:2522](output.txt)) |
| Own capital spent | 0 (flash loan repaid, fee 0) |
| USDC net | 0 ([output.txt:2705](output.txt)) |
| **Net profit** | **+1,977 ETH ≈ \$5.6M** at ~\$2,836 per ETH ([output.txt:2098](output.txt)) |
| Left behind | 1,977 ETH of debt with no collateral |

The PoC shows the result through the balances it logs: `ETH Balance of fETH_127_Pool after borrowing: 0` and `ETH Balance of me after borrowing: 1977` ([output.txt:1569-1570](output.txt)). The documented total loss across all exploited Fuse pools that day was ~\$80M.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant V as Balancer Vault
    participant A as Attacker contract
    participant FU as fUSDC-127
    participant C as Comptroller
    participant FE as fETH-127

    V->>A: flash loan 150,000,000 USDC, fee 0
    A->>FU: mint 15,000,000 USDC
    A->>C: enterMarkets fUSDC
    Note over A,C: 15M USDC is real collateral, worth about 5,289 ETH

    A->>FE: borrow 1,977 ETH
    FE->>C: borrowAllowed?
    C-->>FE: yes, the loan is covered

    rect rgba(255, 55, 85, 0.16)
    Note over A,FE: The ETH has left, the debt is not written yet
    FE->>A: call with 1,977 ETH, receive runs
    A->>C: exitMarket fUSDC
    C->>FE: what does the attacker owe?
    FE-->>C: 0
    C-->>A: ok, fUSDC is no longer collateral
    end

    FE->>FE: accountBorrows = 1,977 ETH, too late
    A->>FU: redeemUnderlying 15,000,000 USDC
    FU->>C: redeemAllowed?
    C-->>FU: yes, fUSDC is not collateral
    FU-->>A: 15,000,000 USDC
    A->>V: repay 150,000,000 USDC
    Note over A: Keeps 1,977 ETH, owes 1,977 ETH with nothing behind it
```

### What the Comptroller sees, step by step

```mermaid
flowchart TD
    S0["Before borrow<br/>collateral: 15M USDC<br/>debt on the books: 0"]
    S1["ETH sent, receive running<br/>attacker holds 1,977 ETH<br/>debt on the books: still 0"]
    S2["exitMarket accepted<br/>collateral: none<br/>debt on the books: still 0"]
    S3["borrow finishes<br/>collateral: none<br/>debt on the books: 1,977 ETH"]
    S4["USDC redeemed, flash loan repaid<br/>attacker keeps 1,977 ETH<br/>the pool keeps an unbacked debt"]

    S0 -->|"doTransferOut"| S1
    S1 -->|"re-enter: exitMarket(fUSDC)"| S2
    S2 -->|"accountBorrows written"| S3
    S3 -->|"redeemUnderlying, repay"| S4

    style S1 fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
    style S2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
    style S4 fill:#fff3e0,stroke:#ef6c00,color:#1a1a1a
```

### The order inside `borrowFresh()`: vulnerable and fixed

```mermaid
flowchart TD
    A["1. check: borrowAllowed passes"]
    A -->|"vulnerable"| V1["2. send the ETH<br/>receive() runs, books show debt 0"]
    V1 --> V2["exitMarket releases the collateral"]
    V2 --> V3["3. write the debt<br/>nothing backs it"]
    A -->|"fixed"| F1["2. write the debt"]
    F1 --> F2["3. send the ETH<br/>receive() runs, books show debt 1,977 ETH"]
    F2 --> F3["exitMarket is refused"]

    style V1 fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
    style V3 fill:#ffcdd2,stroke:#c62828,stroke-width:2px,color:#1a1a1a
    style F1 fill:#c8e6c9,stroke:#2e7d32,color:#1a1a1a
    style F3 fill:#c8e6c9,stroke:#2e7d32,color:#1a1a1a
```

---

## Why each magic number

- **`1977 ether` (the borrow):** the pool's ETH cash rounded down to a whole number, 1,977.58 ETH ([output.txt:1888](output.txt)). `borrowFresh` refuses to lend more than the market holds.
- **`15_000_000_000_000` (15M USDC of collateral):** worth ~5,289 ETH before the collateral factor, comfortably more than the loan needs. The loan must pass an honest solvency check, so the collateral has to be real. It only has to stay for a moment.
- **`150_000_000 * 10**6` (150M USDC flash loan):** ten times what this leg uses. 15M would be enough for Pool 127, and with a zero fee the extra costs nothing.
- **ETH burn at the start:** the PoC empties its own ETH balance so that the 1,977 ETH at the end is clearly the stolen amount ([output.txt:1564-1565](output.txt)).

---

## Remediation

1. **Write the debt before sending the funds.** Move the three storage writes in `borrowFresh()` above `doTransferOut()`. This is the actual fix, shown below. Apply the same order in `redeemFresh()`.
2. **Extend the reentrancy lock to the Comptroller.** `exitMarket()` changes what counts as collateral, so it should refuse to run while any market in the pool is in the middle of an action. Checking the existing `_notEntered` flag at the top of `exitMarket()` would have stopped this attack too.
3. **List every function that reads the unfinished state, not only the ones that write it.** A lock on one contract does not protect another contract that trusts its numbers. When adding a lock, search for each caller of `getAccountSnapshot()`.
4. **Treat a native ETH transfer as a call to untrusted code.** Replacing `transfer()` with `call` is reasonable, since `transfer()` breaks some contract wallets. It removes a protection the original code relied on, so the ordering has to be reviewed at the same time.
5. **Test with a hostile receiver.** A borrower contract whose `receive()` calls each public function of the pool finds this bug in one run.

---

## Fix

**Record the new borrow before sending the borrowed ETH.** `CToken.borrowFresh()` now writes
`accountBorrows[borrower]` and `totalBorrows` before `doTransferOut()` hands the ETH to the
borrower, instead of after (Checks-Effects-Interactions). Nothing else changes: same storage
layout, same interface, no new guard. This is the `borrowFresh()` hunk of the fix Rari Capital
wrote on the day of the exploit ([Rari-Capital/compound-protocol PR #9](https://github.com/Rari-Capital/compound-protocol/pull/9),
"reentrancy fix", commit `78c15b2`), applied verbatim to the verified `CEtherDelegate` source.

```diff
         /////////////////////////
         // EFFECTS & INTERACTIONS
         // (No safe failures beyond this point)
+
+        /* We write the previously calculated values into storage */
+        accountBorrows[borrower].principal = vars.accountBorrowsNew;
+        accountBorrows[borrower].interestIndex = borrowIndex;
+        totalBorrows = vars.totalBorrowsNew;
 
         /*
          * We invoke doTransferOut for the borrower and the borrowAmount.
          *  Note: The cToken must handle variations between ERC-20 and ETH underlying.
          *  On success, the cToken borrowAmount less of cash.
          *  doTransferOut reverts if anything goes wrong, since we can't be sure if side effects occurred.
          */
         doTransferOut(borrower, borrowAmount);
 
-        /* We write the previously calculated values into storage */
-        accountBorrows[borrower].principal = vars.accountBorrowsNew;
-        accountBorrows[borrower].interestIndex = borrowIndex;
-        totalBorrows = vars.totalBorrowsNew;
-
         /* We emit a Borrow event */
         emit Borrow(borrower, borrowAmount, vars.accountBorrowsNew, vars.totalBorrowsNew);
```

**Why it stops the exploit.** Fuse's `CEther.doTransferOut()` sends ETH with a full-gas `call`, so
the borrower's `receive()` runs in the middle of `borrowFresh()`. In the original code the debt was
written only after that call returned, so inside `receive()` the attacker's account showed no fETH
debt: `exitMarket(fUSDC)` passed its liquidity check and took the 15M USDC out of the collateral
set, and `redeemUnderlying` then returned it. The 1,977 ETH debt was booked afterwards with nothing
behind it. With the fix the debt is already recorded when `receive()` runs, so `exitMarket` sees a
shortfall and returns `REJECTION` (14), fUSDC stays in the market, `redeemUnderlying` is refused with
`INSUFFICIENT_LIQUIDITY` (1004), and the attacker can hand back only 135M of the 150M USDC flash
loan. Balancer reverts with `BAL#515` (`INVALID_POST_LOAN_BALANCE`): fETH-127 keeps its 1,977.58 ETH
and no debt is left behind.

**Provenance.** Rari's PR #9 (opened 30 Apr 2022, still unmerged; Fei paused all Fuse borrowing
after the exploit) moves the storage writes above `doTransferOut()` in both `borrowFresh()` and
`redeemFresh()` and switches `CEther.doTransferOut()` to `transfer()`. Only the `borrowFresh()` hunk
is adopted: it is the step this attack re-enters through. The `redeemFresh()` reorder closes a sibling
path this PoC does not use, and `transfer()` would also cut off contract wallets that need more than
2,300 gas. The root cause is this ordering, as
[CertiK's analysis](https://www.certik.com/resources/blog/revisiting-fei-protocol-incident) describes
(it also notes that Rari's earlier reentrancy locks did not cover `exitMarket()`).

**Verified with Foundry.** The patched source ([patch/src/CToken.sol](patch/src/CToken.sol)) compiles
with the on-chain `CEtherDelegate`'s exact settings (solc 0.5.17, optimizer 200 runs; the original
source reproduces the deployed bytecode) and is etched over the implementation `0xd77E…3cbF` that the
fETH-127 proxy delegatecalls into ([patch/runtime/](patch/runtime/0xd77e28a1b9a9cfe1fc2eee70e391c05d25853cbf.hex)).
[test/Rari_patch.sol](test/Rari_patch.sol) runs the PoC's attack against both versions at block
14,684,813:

```bash
_shared/run_poc.sh 2022-04-Rari_exp --match-path test/Rari_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_borrowWithoutCollateralDrainsPool` (control, original code) | PASS: fETH-127 1,977.58 → 0.58 ETH; attacker keeps 1,977 ETH, owes 1,977 ETH and holds 0 fUSDC collateral |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `BAL#515`; fETH-127 stays at 1,977.58 ETH, attacker 0 ETH, no debt |
| `test_patched_reentrantExitMarketRefused` (same re-entry, no flash loan) | PASS: `exitMarket` inside `receive()` returns 14, `redeemUnderlying` returns 1004, the 1,977 ETH debt stays backed by the 15M USDC |
| `test_patched_borrowRepayStillWorks` (functionality) | PASS: supply 1M USDC, borrow 10 ETH (debt and `totalBorrows` recorded), repay, exit and redeem all 1M USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `borrowFresh()`. "Go to the fix" jumps to the debt being written before
the ETH is sent; the walkthrough follows the refused `exitMarket()` to the failed flash-loan repayment.

---

## How to reproduce

The PoC runs **offline** via the shared harness, which serves the fork from a local `anvil_state.json` snapshot pinned to block 14,684,813. `createSelectFork` points at the local anvil port (`http://127.0.0.1:8545`), so **no public RPC is required** (none is named in `foundry.toml`):

```bash
_shared/run_poc.sh 2022-04-Rari_exp --mt testExploit -vvvvv
```

- **Fork:** Ethereum mainnet state at block **14,684,813**, replayed from `anvil_state.json` (no archive RPC needed).
- **EVM:** `foundry.toml` sets `evm_version = "cancun"`; the verified victim contracts were deployed with solc 0.5.17, optimizer on / 200 runs.
- **Test function:** `testExploit()` in `test/Rari_exp.sol` ([Rari_exp.sol](test/Rari_exp.sol)).

Expected tail ([output.txt:1561-1572](output.txt), [output.txt:2726-2728](output.txt)):

```
Ran 1 test for test/Rari_exp.sol:ContractTest
[PASS] testExploit() (gas: 1259762)
Logs:
  ETH Balance of fETH_127 before borrowing: 1977
  ETH Balance after sending to blackHole: 0
  Borrow USDC from balancer: 150000000000000
  fETH Balance after minting: 0
  USDC balance after minting: 135000000000000
  ETH Balance of fETH_127_Pool after borrowing: 0
  ETH Balance of me after borrowing: 1977
  USDC balance after borrowing: 150000000000000
  USDC balance after repayying: 0

Suite result: ok. 1 passed; 0 failed; 0 skipped; finished in 29.42s (27.75s CPU time)
```

The two load-bearing log lines — `ETH Balance of fETH_127_Pool after borrowing: 0` and `ETH Balance of me after borrowing: 1977` — show that the ETH left the pool and stayed with the attacker. The balances are logged in whole ETH, so the pool's remaining 0.58 ETH prints as `0`.

---

*Reference: Rari Capital / Fei Protocol Fuse exploit — Apr 30, 2022 (~$80M total drained). Background and impact figure documented in public incident reports. The root cause is described in [CertiK's analysis](https://www.certik.com/resources/blog/revisiting-fei-protocol-incident) and in Rari's own fix, [compound-protocol PR #9](https://github.com/Rari-Capital/compound-protocol/pull/9). This PoC reproduces the Pool 127 leg from the verified on-chain state at block 14,684,813; the verbose Foundry trace is in [output.txt](output.txt).*

# Open Dollar — incorrect calculations for surplus auction creation

> **Vulnerability classes:** underflow · known-pattern · direct-drain · integer-bounds

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau_exp.sol](test/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau.md -->
<!-- date: 2023-10 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH — ONE_HUNDRED_WAD used instead of WAD creates 99× inflated ghost surplus auctions and double-counts surplus** |
| **Protocol** | Open Dollar |
| **Vulnerable code** | `AccountingEngine` |
| **Bug class** | underflow |
| **Finding** | Code4rena — Open Dollar, 2023-10 · #29347 · reporter **tnquanghuy0512** |
| **Report** | [code4rena.com/reports/2023-10-opendollar](https://code4rena.com/reports/2023-10-opendollar) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau.md) |
| **Status** | Audit finding — caught in review, not exploited on-chain. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps
the vulnerable logic **verbatim** (marked `@> VULN`) and reduces dependencies
to the minimum needed to show the claimed harm.

---

## TL;DR

1. auctionSurplus compares surplusTransferPercentage to ONE_HUNDRED_WAD (always true).
2. amountToSell uses wmul(ONE_HUNDRED_WAD - pct) → ~99× surplusAmount.
3. At 100% transfer, a ghost auction of 297 still starts while 3 is transferred.
4. Double-counting breaks accounting and can underflow elsewhere.

---

## The vulnerable code

See `test/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau.sol` — the `@> VULN` marker is on the blamed line (line 130 in the synthetic).

## Root cause

Percentage math uses ONE_HUNDRED_WAD (100e18) where WAD (1e18) is required.

## Preconditions

Protocol operating conditions that make the path reachable (see finding report). No exotic privileges beyond those the real call path requires.

## Attack walkthrough

From [output.txt](output.txt): the `Exploit.run()` path executes the attack end-to-end and `require`s the harm.

## Diagrams

```mermaid
flowchart TD
    A[Setup reduced protocol state] --> B[Trigger vulnerable path]
    B --> C[VULN line executes]
    C --> D[Harm asserted]
```

## Impact

Massively inflated surplus auctions plus full transfer — accounting insolvency risk.

## Fix

**Size surplus auctions with WAD and skip the auction at 100%.** `auctionSurplus` compares `surplusTransferPercentage` to `WAD` (1e18) and sells `surplusAmount.wmul(WAD - surplusTransferPercentage)`. The same `WAD` expression is stored in `lastAuctionAmountToSell`. Storage layout and the function signature are unchanged. This is the fix Open Dollar shipped ([PR 254](https://github.com/open-dollar/od-contracts/pull/254)).

```diff
-    /// @notice Verbatim-shape auctionSurplus with the two ONE_HUNDRED_WAD bugs.
+    /// @notice auctionSurplus sizes the auction with WAD and skips it at 100%.
     function auctionSurplus() external returns (uint256 _id) {
         if (surplusTransferPercentage > WAD) revert AccEng_surplusTransferPercentOverLimit();
         if (surplusAmount == 0) revert AccEng_NullAmount();
         if (extraSurplusReceiver == address(0)) revert AccEng_NullSurplusReceiver();

         uint256 _coinBalance = safeEngine.coinBalance(address(this));
         uint256 _debtBalance = safeEngine.debtBalance(address(this));
         (_coinBalance, _debtBalance) = _settleDebt(_coinBalance, _debtBalance, _unqueuedUnauctionedDebt(_debtBalance));

         if (_coinBalance < _debtBalance + surplusAmount + surplusBuffer) {
             revert AccEng_InsufficientSurplus();
         }

         // auction surplus percentage
         // FIX: if (surplusTransferPercentage < WAD)
-        if (surplusTransferPercentage < ONE_HUNDRED_WAD) { // @> VULN: ONE_HUNDRED_WAD always true for valid pct
+        if (surplusTransferPercentage < WAD) { // 100% (WAD) transfers the surplus and opens no auction
             // FIX: surplusAmount.wmul(WAD - surplusTransferPercentage)
             _id = surplusAuctionHouse.startAuction(
-                surplusAmount.wmul(ONE_HUNDRED_WAD - surplusTransferPercentage), // @> VULN: 99x inflate
+                surplusAmount.wmul(WAD - surplusTransferPercentage), // remainder: surplusAmount * (WAD - pct) / WAD
                 0
             );
-            lastAuctionAmountToSell = surplusAmount.wmul(ONE_HUNDRED_WAD - surplusTransferPercentage);
+            lastAuctionAmountToSell = surplusAmount.wmul(WAD - surplusTransferPercentage);
             lastSurplusTime = block.timestamp;
         }
```

**Why it stops the exploit.** `run()` still calls `auctionSurplus` with `surplusTransferPercentage` of 1e18 and `surplusAmount` of 3e18. `1e18 < WAD` is false, so `startAuction` is not called and `lastAmountToSell` stays 0 instead of 297e18. The transfer of 3e18 still executes inside that call, then `require(amountToSell == 297e18, "inflated amountToSell not demonstrated")` reverts and rolls the transfer back: auction count stays 0, the extra receiver's balance stays 0, and the engine keeps its 3e18. An honest 100% call, without that require, transfers the 3e18 and opens no auction. An honest 50% call sells 1.5e18 and transfers 1.5e18; the old formula would have sold 298.5e18.

**Provenance.** Open Dollar shipped the two substitutions in [PR 254](https://github.com/open-dollar/od-contracts/pull/254) (commit `3e869efa0aab840c48636838fef4356d6039ec7f`): the `if` and the amount passed to `startAuction` use `WAD` instead of `ONE_HUNDRED_WAD`. That commit still passes `wmul(ONE_HUNDRED_WAD - pct)` to the `AuctionSurplus` event. This reduction stores that figure in `lastAuctionAmountToSell` rather than emitting it, so the patch applies `WAD` there too. The Code4rena recommendation is the same two substitutions and likewise leaves the emit on `ONE_HUNDRED_WAD`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau.sol](patch/src/test/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau.sol);
[test/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau_patch.sol](test/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau_patch.sol)
runs the same `Exploit` against it.

```bash
cd 29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: auction of 297e18 created, full 3e18 transferred, receiver balance 3e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `inflated amountToSell not demonstrated`; auction count 0, receiver balance 0, engine keeps 3e18 |
| `test_patched_fullTransferSkipsAuction` (functionality) | PASS: 100% opens no auction and transfers 3e18 to the receiver; engine balance 0 |
| `test_patched_halfSplitAuctionsTheRemainder` (functionality) | PASS: 50% sells 1.5e18 and transfers 1.5e18; engine keeps the unsold 1.5e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `surplusTransferPercentage < WAD` check that skips the auction when the percentage is 1e18.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/29347-h-01-incorrect-calculations-for-surplus-auction-creation-cau.md)
- [Code4rena report](https://code4rena.com/reports/2023-10-opendollar)
- Protocol source: https://github.com/open-dollar/od-contracts

# Gondi — settleWithBuyout skips LoanManager.loanLiquidation

> **Vulnerability classes:** vuln/liquidation-logic · vuln/accounting · vuln/locked-funds

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/35208-h-06-function-settlewithbuyout-does-not-call-loanmanagerloan.sol](test/35208-h-06-function-settlewithbuyout-does-not-call-loanmanagerloan.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/35208-h-06-function-settlewithbuyout-does-not-call-loanmanagerloan.md -->
<!-- date: 2024-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — buyout pays pool lenders via `safeTransferFrom` but never calls `loanLiquidation()`, so outstanding/cash accounting stays stale and repaid principal is unclaimable |
| **Protocol** | [Gondi](https://www.gondi.xyz) — NFT multi-source lending / pool LoanManager |
| **Vulnerable code** | `AuctionWithBuyoutLoanLiquidator.settleWithBuyout` repay loop (no LoanManager hook) |
| **Bug class** | Missing liquidation accounting callback on buyout path |
| **Finding** | Code4rena — Gondi, 2024-04 · #35208 · reporter **minhquanym** |
| **Report** | [code4rena.com/reports/2024-04-gondi](https://code4rena.com/reports/2024-04-gondi) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/35208-h-06-function-settlewithbuyout-does-not-call-loanmanagerloan.md) |
| **Status** | Audit finding — confirmed; mitigated by adding `loanLiquidation` call |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Gondi Pool implements `LoanManager.loanLiquidation` to clear outstanding and credit cash/queues.
2. `settleWithBuyout` transfers owed principal to other lenders (including the Pool) and calls `loanLiquidated` on the loan contract.
3. It never calls `loanLiquidation` on pool lenders → accounting diverges from token balances.
4. Depositors cannot withdraw the returned principal (locked / unaccounted).

## The vulnerable code

```solidity
// AuctionWithBuyoutLoanLiquidator.settleWithBuyout
for (uint256 i; i < _loan.tranche.length;) {
    if (i != largestTrancheIdx) {
        // ... compute owed ...
        asset.safeTransferFrom(msg.sender, thisTranche.lender, owed);
        // @> VULN: no ILoanManager(lender).loanLiquidation(...)
    }
}
IMultiSourceLoan(_auction.loanAddress).loanLiquidated(_auction.loanId, _loan);
// FIX: for each pool lender, call loanLiquidation with principal/received
```

## Root cause

Buyout treats every other lender as a passive EOA address that only needs a token transfer. Pool lenders also need the LoanManager callback that updates outstanding principal and `getTotalReceived` / cash. Without it, tokens sit on the Pool while share accounting still believes the principal is on loan.

## Attack walkthrough

1. Depositors fund the Pool; Pool books a junior tranche.
2. Multi-tranche auction opens (main lender + Pool junior).
3. Main lender `settleWithBuyout` — pays Pool its principal from the buyer's wallet.
4. Pool `balanceOf` rises; `outstanding` and `cashAccounting` stay stale.
5. Depositors can only withdraw liquid cashAccounting — repaid principal is locked.

## Diagrams

```mermaid
sequenceDiagram
  participant Main as MainLender
  participant House as AuctionHouse
  participant Pool as GondiPool
  Main->>House: settleWithBuyout
  Main->>Pool: safeTransferFrom owed principal
  House->>House: loanLiquidated only
  Note over Pool: outstanding uncleared<br/>cashAccounting stale
  Note over Pool: repaid principal locked
```

## Impact

Pool depositors lose access to principal returned via buyout until (if ever) accounting is manually repaired. High severity accounting break on the liquidation buyout path.

## Fix

**Call loanLiquidation() on a LoanManager lender paid by the buyout.** `settleWithBuyout` still
pays every non-main tranche lender with `safeTransferFrom`; right after the transfer it now calls
`loanLiquidation()` on a lender that is a LoanManager (the Pool). Nothing else changes: the
storage layout, the external interface and the `Pool` contract are as before. This is the fix
Gondi shipped for H-06 (`pixeldaogg/florida-contracts` PR #371, quoted in the
[Code4rena mitigation review](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/55)).

```diff
         MockERC20 asset = MockERC20(_auction.asset);
-        // @audit Repay lender but not call LoanManager.loanLiquidation()
+        // FIX: repay each lender, then call loanLiquidation() if it is a LoanManager (Gondi's fix)
         for (uint256 i; i < _loan.tranche.length;) {
             if (i != largestTrancheIdx) {
-                // Verbatim repay path: transfer owed to other lenders only.
+                // No LoanManagerRegistry in this reduction: a lender with code is the Pool.
                 uint256 owed = _loan.tranche[i].principalAmount;
-                // FIX: if lender is LoanManager, also call loanLiquidation(...)
-                // @> VULN: pays the pool without LoanManager.loanLiquidation()
-                asset.safeTransferFrom(msg.sender, _loan.tranche[i].lender, owed);
+                address lender = _loan.tranche[i].lender;
+                asset.safeTransferFrom(msg.sender, lender, owed);
+                if (lender.code.length != 0) Pool(lender).loanLiquidation(_auction.loanId, owed, 0, 0, 0, owed, 0);
             }
```

**Why it stops the exploit.** The harm is the gap between the Pool's balance and its accounting:
the buyout hands the Pool its 50e18 principal, but `outstanding` stays at 50e18 and
`cashAccounting` at 50e18, so depositors can withdraw only 50e18 of the 100e18 the Pool holds. With
the fix the Pool's `loanLiquidation()` runs for that 50e18: `outstanding` drops to 0 and
`cashAccounting` rises to 100e18. The run's check that outstanding was *not* cleared
(`require(outstandingAfter == POOL_PRINCIPAL)`) reverts with `outstanding not cleared` and the
whole run is rolled back. Replaying the same steps against the patched contracts, the Pool holds
100e18, has 0 locked, and the depositor withdraws the full 100e18.

**Provenance.** Gondi's fix, as quoted in the mitigation reviews (also
[#46](https://github.com/code-423n4/2024-05-gondi-mitigation-findings/issues/46)), both
"Mitigation confirmed": after `asset.safeTransferFrom(msg.sender, thisTranche.lender, owed)`, if
`getLoanManagerRegistry.isLoanManager(thisTranche.lender)` it calls
`LoanManager(thisTranche.lender).loanLiquidation(loanId, principalAmount, aprBps, accruedInterest, protocolFee, owed, startTime)`.
This reduction has no `LoanManagerRegistry` and no interest fields, so the patch treats a lender
with code as the LoanManager and passes principal = received = `owed` with zero APR, interest and
fee. Production code must keep the registry check: calling `loanLiquidation()` on any contract
lender would make a buyout revert for a lender that is a plain smart wallet. The same PR also
changed the interest owed to run to the loan end time; that belongs to another finding (M-16) and
is left out.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/35208-h-06-function-settlewithbuyout-does-not-call-loanmanagerloan.sol](patch/src/test/35208-h-06-function-settlewithbuyout-does-not-call-loanmanagerloan.sol);
[test/35208-h-06-function-settlewithbuyout-does-not-call-loanmanagerloan_patch.sol](test/35208-h-06-function-settlewithbuyout-does-not-call-loanmanagerloan_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_settleWithBuyout_skips_loanLiquidation_locks_principal` (control, original code) | PASS: outstanding still 50e18, 50e18 locked unaccounted on the Pool |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `outstanding not cleared`, nothing stuck on the Pool; the replayed steps give outstanding 0, cashAccounting 100e18, locked 0, and a full 100e18 withdrawal |
| `test_patched_buyoutPaysEoaAndBooksPoolLender` (functionality) | PASS: an EOA junior lender is paid 30e18 by plain transfer, the Pool's 40e18 is booked (cash 100e18, outstanding 0), only the main lender can settle and a second settle reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed auction house. "Go to the fix" stops on the new `loanLiquidation()` call
right after the Pool is paid.

## Taxonomy

- genome: liquidation-logic, data-corruption/price-manipulation, liquidation-underwater, timestamp-dependence
- sector: lending, token, vault
- severity: high
- platform: code4rena

## Sources

- [AuditVault finding #35208](https://github.com/Auditware/AuditVault/blob/main/findings/35208-h-06-function-settlewithbuyout-does-not-call-loanmanagerloan.md)
- [Code4rena report 2024-04-gondi](https://code4rena.com/reports/2024-04-gondi)
- Reduced from [code-423n4/2024-04-gondi@b9863d7](https://github.com/code-423n4/2024-04-gondi/blob/b9863d73c08fcdd2337dc80a8b5e0917e18b036c/src/lib/AuctionWithBuyoutLoanLiquidator.sol) `settleWithBuyout` + [Pool.sol loanLiquidation](https://github.com/code-423n4/2024-04-gondi/blob/b9863d73c08fcdd2337dc80a8b5e0917e18b036c/src/lib/pools/Pool.sol#L449-L463)

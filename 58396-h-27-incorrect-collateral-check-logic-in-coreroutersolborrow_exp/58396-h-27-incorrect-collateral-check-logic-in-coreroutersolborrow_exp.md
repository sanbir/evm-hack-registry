# LEND: the first borrow in a market compares collateral with zero

> **Vulnerability classes:** `vuln/logic/wrong-condition` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58396-h-27-incorrect-collateral-check-logic-in-coreroutersolborrow.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 lUSD borrowed against 100 of collateral value |
| **Vulnerable contract** | `CoreRouter.borrow` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Solvency check uses a borrow amount that is 0 on the first borrow |

## TL;DR

`borrow` asks `getHypotheticalAccountLiquidityCollateral` for the post-borrow debt and collateral, then ignores that debt. It builds `borrowAmount` from the caller's stored borrow index. On the first borrow in the market the index is 0, so `borrowAmount` is 0. `require(collateral >= borrowAmount)` is `require(100 >= 0)`. The router then transfers 1000 lUSD out of the suppliers' reserve.

## The vulnerable code

```solidity
uint256 borrowAmount = currentBorrow.borrowIndex != 0
    ? ((borrowed * LTokenInterface(_lToken).borrowIndex()) / currentBorrow.borrowIndex)
    : 0;

require(collateral >= borrowAmount, "Insufficient collateral"); // @> VULN: first borrow sets borrowAmount to 0, so collateral >= 0 always passes
```

`borrowed` in this run is 1000 and `collateral` is 100. The check that matches the liquidity helper is `require(collateral >= borrowed)`.

## Preconditions

- The caller has no borrow record in this market, so `borrowIndex` is 0.
- Collateral value is 100. The requested borrow prices to 1000.
- The lToken reserve holds at least 1000 of underlying, funded by other suppliers.

## Attack walkthrough

1. Record 100 of collateral value.
2. Call `borrow(1000)`. The hypothetical result is debt 1000 and collateral 100.
3. The stored borrow index is 0, so the amount compared with collateral is 0.
4. `100 >= 0` passes.
5. The lToken pays 1000 underlying to the router and the router forwards it to the caller. The reserve falls from 2000 to 1000.
6. The control compares collateral with the hypothetical debt and reverts. The reserve stays 2000.

## Diagrams

```mermaid
flowchart TD
    A["Caller has 100 collateral and no borrow in this market"] --> B["borrow 1000 asks for hypothetical liquidity"]
    B --> C["Helper returns debt 1000 and collateral 100"]
    C --> D["VULN: borrowIndex is 0 so the checked amount is 0"]
    D --> E["100 is at least 0 and the require passes"]
    E --> F["1000 lUSD leaves the suppliers reserve"]
    C --> G["Control requires collateral at least the hypothetical debt"]
    G --> H["100 is below 1000 and the borrow reverts"]
```

## Impact

A first-time borrower in a market receives 1000 lUSD while posting collateral the protocol itself values at 100. The extra 900 is bad debt against the suppliers who funded the reserve. The same call reverts if the check uses the hypothetical debt.

## Fix

**Compare collateral with the hypothetical debt in borrow.** The solvency check in
`CoreRouter.borrow` becomes `require(collateral >= borrowed)`, where `borrowed` is the post-borrow
debt that `getHypotheticalAccountLiquidityCollateral` already returns. That one line is the only
change: the storage layout and the interface are as before. The index-rescaled `borrowAmount` is
still computed for the PoC's `lastBorrowAmount` record, but nothing checks it any more.

```diff
         lastBorrowed = borrowed;
         lastCollateral = collateral;
 
-        require(collateral >= borrowAmount, "Insufficient collateral"); // @> VULN: first borrow sets borrowAmount to 0, so collateral >= 0 always passes
+        require(collateral >= borrowed, "Insufficient collateral"); // FIX: compare collateral with the hypothetical debt itself, not an index-rescaled copy that is 0 on a first borrow
 
         enterMarkets(_lToken);
```

**Why it stops the exploit.** The attack relies on the zero branch of the ternary: the caller has
no borrow record in this market, so `borrowAmount` is 0 and `100 >= 0` passes. The fixed check
compares 100 of collateral with the 1000 of debt the helper returned. `100 >= 1000` fails, so
`borrow` reverts with `Insufficient collateral` before the lToken pays anything out. The revert
unwinds `run()`: the attacker receives 0 lUSD, no debt is booked, and the reserve keeps all 2000
lUSD.

**Provenance.** This is the mitigation of Sherlock issue
[#1010](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/1010):
compare the collateral and borrowed values returned by `getHypotheticalAccountLiquidityCollateral`
and drop the borrow-index rescaling from the check. Sherlock lists a sponsor fix commit
(`tenfinance/Lend-V2@8df0853`), but that repository is not public, so the shipped code could not
be compared with this patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58396-h-27-incorrect-collateral-check-logic-in-coreroutersolborrow.sol](patch/src/test/58396-h-27-incorrect-collateral-check-logic-in-coreroutersolborrow.sol);
[test/58396-h-27-incorrect-collateral-check-logic-in-coreroutersolborrow_patch.sol](test/58396-h-27-incorrect-collateral-check-logic-in-coreroutersolborrow_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_first_borrow_bypasses_collateral_check` (control, original code) | PASS: 1000 lUSD borrowed against 100 of collateral, checked amount 0, reserve 2000 → 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Insufficient collateral`; attacker gets 0, no borrow record, reserve keeps 2000 lUSD |
| `test_patched_collateralizedBorrowStillWorks` (functionality) | PASS: 1000 borrowed against 1500 of collateral, a second borrow in the same market succeeds, 1000 against 100 reverts, a borrow equal to the collateral passes |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the check that now compares 100
with 1000 and reverts.

## How to reproduce

```bash
cd 58396-h-27-incorrect-collateral-check-logic-in-coreroutersolborrow_exp
forge test -vv
```

`test_exploit_first_borrow_bypasses_collateral_check` asserts 1000 received, a zeroed check, and 1000 left in a reserve that started at 2000. `test_control_compare_hypothetical_debt_reverts` asserts the fixed router reverts and the reserve is intact.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58396-h-27-incorrect-collateral-check-logic-in-coreroutersolborrow.md
- Sherlock issue 1010: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/1010
- Borrow: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CoreRouter.sol#L153

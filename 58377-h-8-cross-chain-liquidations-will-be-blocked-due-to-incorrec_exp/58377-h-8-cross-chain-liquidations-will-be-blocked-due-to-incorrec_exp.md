# LEND: cross-chain liquidation cap ignores destination-chain debt

> **Vulnerability classes:** `vuln/logic/liquidation-logic` · `vuln/bridge/missing-validation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58377-h-8-cross-chain-liquidations-will-be-blocked-due-to-incorrec.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 500 repay of a real 1000 destination-chain debt is rejected. Collateral is not seized |
| **Vulnerable contract** | `LendStorage.getMaxLiquidationRepayAmount` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Liquidation cap reads only same-chain-origin borrows |

## TL;DR

`getMaxLiquidationRepayAmount` sizes a cross-chain liquidation with `borrowWithInterest`. That helper sums borrows that originated on the current chain. A borrow whose destination is the current chain, and whose source is another chain, is stored and then skipped. The cap is 0. The router's `require(repayAmount <= maxLiquidationAmount)` reverts a 500 repay of a 1000 debt, so the position cannot be liquidated.

## The vulnerable code

```solidity
currentBorrow += isSameChain
    ? borrowWithInterestSame(borrower, lToken)
    : borrowWithInterest(borrower, lToken); // @> VULN: destination-chain borrows are absent from borrowWithInterest, so the cap is 0
uint256 maxRepay = (currentBorrow * closeFactorMantissa) / 1e18;
```

`borrowWithInterest` keeps a collateral row only when `destEid == currentEid && srcEid == currentEid`. An inbound cross-chain borrow has a different `srcEid`, so it adds nothing.

The fix counts borrows whose destination is this chain:

```diff
- if (collaterals[i].destEid == currentEid && collaterals[i].srcEid == currentEid)
+ if (collaterals[i].destEid == currentEid)
```

## Preconditions

- Close factor is 50 percent.
- The borrower owes 1000 on this chain from a borrow that originated on another chain.
- No same-chain borrow of that token is open, so the other mapping is empty.
- A liquidator repays 500, the close-factor maximum of the real debt.

## Attack walkthrough

1. The destination ledger records principal 1000, source chain 1, destination chain 2.
2. `getMaxLiquidationRepayAmount` calls `borrowWithInterest` because this is not a same-chain liquidation.
3. The collateral row fails the `srcEid == currentEid` filter. `currentBorrow` stays 0.
4. `maxRepay` is 0 times the close factor.
5. The router reverts `Exceeds max liquidation` on a 500 repay.
6. The control that counts destination borrows returns a cap of 500.

## Diagrams

```mermaid
flowchart TD
    A["Inbound borrow of 1000 is stored as destination collateral"] --> B["Liquidation asks for the cross-chain cap"]
    B --> C["VULN: borrowWithInterest keeps only same-source rows"]
    C --> D["Cap is 0 instead of 500"]
    D --> E["Router reverts the 500 repay"]
    E --> F["Collateral is not seized and the debt stays open"]
    B --> G["Control counts rows whose destination is this chain"]
    G --> H["Control cap is 500 and the repay is inside it"]
```

## Impact

Liquidators cannot close an underwater cross-chain debt on the chain where the collateral sits. In this run the real debt is 1000, the fair close-factor repay is 500, and the computed cap is 0. The collateral that should have been seized stays where it is. Lenders are left with debt that the liquidation path will not reduce.

## Fix

**Size the cross-chain liquidation cap from the debt whose destination is this chain.** The
cross-chain arm of `getMaxLiquidationRepayAmount` now calls a new `borrowWithInterestDestination`,
which sums every `crossChainCollaterals` row whose `destEid` is the current chain, scaled by the
borrow index as `borrowWithInterest` does. `borrowWithInterest`, the same-chain arm, the storage
layout and the existing functions are unchanged; the only interface change is the added view.

```diff
-        currentBorrow += isSameChain ? borrowWithInterestSame(borrower, lToken) : borrowWithInterest(borrower, lToken); // @> VULN: destination-chain borrows are absent from borrowWithInterest, so the cap is 0
+        currentBorrow += isSameChain ? borrowWithInterestSame(borrower, lToken) : borrowWithInterestDestination(borrower, lToken); // FIX: cross-chain cap counts the borrows whose destination is this chain
 
         uint256 closeFactorMantissa = LendtrollerInterfaceV2(lendtroller).closeFactorMantissa();
         uint256 maxRepay = (currentBorrow * closeFactorMantissa) / 1e18;
         return maxRepay;
     }
 
+    /// @dev FIX: sums the cross-chain borrows whose destination is this chain, the debt a liquidator repays here.
+    function borrowWithInterestDestination(address borrower, address _lToken) public view returns (uint256) {
+        address _token = lTokenToUnderlying[_lToken];
+        uint256 borrowedAmount;
+
+        Borrow[] memory collaterals = crossChainCollaterals[borrower][_token];
+        for (uint256 i = 0; i < collaterals.length; i++) {
+            if (collaterals[i].destEid == currentEid) {
+                borrowedAmount +=
+                    (collaterals[i].principle * LTokenInterface(_lToken).borrowIndex()) / collaterals[i].borrowIndex;
+            }
+        }
+        return borrowedAmount;
+    }
```

**Why it stops the exploit.** The bug needs the inbound borrow (source chain 1, destination
chain 2) to drop out of the cap. With the fix the row passes the `destEid == currentEid` filter,
so `currentBorrow` is 1000 and the 50 percent close factor gives a cap of 500. The router accepts
the 500 repay, and the run's `require(maxRepay == 0, "cap not zero")` reverts: the liquidation is
no longer blocked.

**Provenance.** The Sherlock issue's Mitigation: add a function that aggregates the user's
cross-chain collaterals of the token whose destination is the current chain, and use it instead
of `borrowWithInterest` for the cross-chain `maxLiquidationAmount`. The sponsor confirmed the
issue and the judging thread links fix commit `81c6354` in `tenfinance/Lend-V2`, but that
repository is not public, so the shipped code could not be checked; the patch follows the
recommendation. The diff under "The vulnerable code" above edits the filter inside
`borrowWithInterest` instead; the patch leaves that helper unchanged and adds a separate
function, as the recommendation asks.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58377-h-8-cross-chain-liquidations-will-be-blocked-due-to-incorrec.sol](patch/src/test/58377-h-8-cross-chain-liquidations-will-be-blocked-due-to-incorrec.sol);
[test/58377-h-8-cross-chain-liquidations-will-be-blocked-due-to-incorrec_patch.sol](test/58377-h-8-cross-chain-liquidations-will-be-blocked-due-to-incorrec_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_cross_chain_liquidation_cap_is_zero` (control, original code) | PASS: cap 0, the 500 repay of the 1000 debt is rejected |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `cap not zero`; on the same state the cap is 500e18 and the router accepts the 500 repay |
| `test_patched_capCountsDestinationDebtOnly` (functionality) | PASS: no debt gives cap 0; 1000 + 400 inbound gives cap 700, 700 passes and 700 + 1 wei reverts; a row destined to another chain is not counted; `borrowWithInterest` and the same-chain arm are unchanged |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `LendStorage`. "Go to the fix" stops on the cross-chain arm that now
calls `borrowWithInterestDestination`.

## How to reproduce

```bash
cd 58377-h-8-cross-chain-liquidations-will-be-blocked-due-to-incorrec_exp
forge test -vv
```

`test_exploit_cross_chain_liquidation_cap_is_zero` asserts the cap is 0 and the 500 repay reverts. `test_control_destination_borrows_allow_half_repay` asserts the destination-aware cap is 500.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58377-h-8-cross-chain-liquidations-will-be-blocked-due-to-incorrec.md
- Sherlock judging issue 578: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/578
- Blamed function: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/LendStorage.sol#L573-L591

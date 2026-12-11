# LEND: liquidation success looks up destEid 0 and leaves 500 escrowed

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58394-h-25-incorrect-desteid-value-in-handleliquidationsuccess-pr.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 500 of the liquidator's escrow stays in the router. A second success call fails the same way. The control with destEid 2 pays 500 out |
| **Vulnerable contract** | `CrossChainRouter._handleLiquidationSuccess` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (the liquidator) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Collateral lookup passes a hardcoded destination chain id |

## TL;DR

`_handleLiquidationSuccess` calls `findCrossChainCollateral` with `destEid` hardcoded to 0. The stored row has `destEid` 2, and the finder requires every field to match. The lookup misses, `require(found)` reverts, and the failure refund never runs. 500 of escrowed repayment stays in the router. A second call reverts the same way. The control passes destEid 2, finds the row, and pays the 500 to the liquidator.

## Background

Sherlock's May 2025 LEND contest, H-25. Several researchers reported that `_handleLiquidationSuccess` in `CrossChainRouter` passes `0` as `destEid`. `LendStorage.findCrossChainCollateral` compares `srcEid`, `destEid`, `borrowedlToken`, and `srcToken`. A stored destination chain id other than 0 can never match. Because the success handler reverts before any refund, the liquidator's escrowed tokens remain in the contract. Issue 328 describes the same stuck-funds result.

## The vulnerable code

```solidity
// @> VULN: destEid is hardcoded to 0, so the stored collateral row is never found
(bool found, uint256 index) = lendStorage.findCrossChainCollateral(
    payload.sender, underlying, currentEid, 0, payload.destlToken, payload.srcToken
);
require(found, "Borrow position not found");
```

The stored row uses `destEid` 2. The finder returns false unless `rows[i].destEid == destEid`.

## Root cause

The success handler does not know the destination chain id yet, and it passes 0 as a placeholder. The finder does not treat 0 as a wildcard. It requires an exact match, so a real row is invisible and the require reverts the message.

## Preconditions

- A cross-chain collateral row exists with `srcEid` 101, `destEid` 2, and the borrowed lToken and source token from the payload.
- 500 of the liquidator's repayment is already escrowed in the router.
- The success message is delivered on the chain that holds the row.

## Attack walkthrough

1. The row is stored with destEid 2.
2. The liquidator escrows 500 into the router.
3. The first success call searches with destEid 0. The finder skips the row. `Borrow position not found` reverts.
4. A second success call reverts the same way. The 500 is still in the router and the liquidator has received nothing from those calls.
5. The control searches with destEid 2, finds the row, and transfers 500 to the liquidator.

## Diagrams

```mermaid
flowchart TD
    A["Collateral row is stored with destEid 2"] --> B["Liquidator escrows 500"]
    B --> C["Success handler searches with destEid 0"]
    C --> D["VULN finder requires an exact destEid match and misses"]
    D --> E["require found reverts and the refund never runs"]
    E --> F["500 stays in the router and a second call fails too"]
    A --> G["Control searches with destEid 2"]
    G --> H["Control pays the 500 to the liquidator"]
```

## Impact

500 of the liquidator's repayment is stuck in the router. The liquidation cannot finish, and repeating the success message does not recover it, because destEid is still 0. The control pays that 500 to the liquidator when the stored destEid is passed through.

## Remediation

Pass the row's real `destEid`, or stop requiring `destEid` when the handler does not know it yet. Do not revert the success path in a way that skips the refund of escrowed tokens.

## Fix

**Match the collateral row on the fields the success handler knows instead of destEid 0.**
`handleLiquidationSuccess` stops calling the exact-match `findCrossChainCollateral` with a
placeholder `destEid` of 0. It loads the user's rows with `getCrossChainCollaterals` and compares
`srcEid`, the borrowed lToken and the source token, which are the fields it does know. The model's
`LendStorage` gains that getter; `findCrossChainCollateral`, the storage layout and the handler's
interface are unchanged.

```diff
+    function getCrossChainCollaterals(address user, address underlying) external view returns (Borrow[] memory) {
+        return collaterals[user][underlying];
+    }
 }
 ...
     function handleLiquidationSuccess(Payload memory payload) external {
         address underlying = lendStorage.lTokenToUnderlying(payload.destlToken);
-        // @> VULN: destEid is hardcoded to 0, so the stored collateral row is never found
-        (bool found, uint256 index) = lendStorage.findCrossChainCollateral(
-            payload.sender, underlying, currentEid, 0, payload.destlToken, payload.srcToken
-        );
-        index;
+        // FIX: destEid is not known here, so match the row on the fields that are known
+        LendStorage.Borrow[] memory rows = lendStorage.getCrossChainCollaterals(payload.sender, underlying);
+        bool found;
+        for (uint256 i = 0; i < rows.length && !found; ++i) {
+            found = rows[i].srcEid == currentEid && rows[i].borrowedlToken == payload.destlToken
+                && rows[i].srcToken == payload.srcToken;
+        }
         require(found, "Borrow position not found");
         usd.transfer(payload.liquidator, payload.amount);
     }
```

**Why it stops the exploit.** The harm is the success message reverting on `Borrow position not
found` while 500 sits escrowed in the router. With the fix, the first success message finds the row
stored at srcEid 101 / destEid 2 and pays the 500 to the liquidator, so nothing is left in the router.
The run requires the first call to have failed, so `require(first == false)` reverts with
`first liquidation reverts` and the whole run is rolled back. Rebuilding the same state (row at
destEid 2, 500 escrowed) and delivering the same message pays the liquidator 500 and leaves 0 in the
router.

**Provenance.** The lead issue
([#979](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/979)) has no
mitigation section. Sherlock records that the LEND team fixed it in `tenfinance/Lend-V2` commit
`8df0853`, but that repository is not public, so the shipped change could not be checked. The patch
follows duplicate
[#328](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/328): do not call
`findCrossChainCollateral` with relaxed requirements, give the handler its own loop, as
`_handleBorrowCrossChainRequest` does. The real `LendStorage` already has `getCrossChainCollaterals`,
and the real `_handleLiquidationSuccess` calls it right after the failing lookup; the model lacked it,
so the patch adds it. The model never used `index`, so it is dropped.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58394-h-25-incorrect-desteid-value-in-handleliquidationsuccess-pr.sol](patch/src/test/58394-h-25-incorrect-desteid-value-in-handleliquidationsuccess-pr.sol);
[test/58394-h-25-incorrect-desteid-value-in-handleliquidationsuccess-pr_patch.sol](test/58394-h-25-incorrect-desteid-value-in-handleliquidationsuccess-pr_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_escrow_stuck` (control, original code) | PASS: 500 left in the router; the liquidator is paid 500 only by the control path |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `first liquidation reverts`; with the same state rebuilt, the success message pays the liquidator 500 and leaves 0 in the router |
| `test_patched_successMatchesKnownFieldsOnly` (functionality) | PASS: picks the matching row among two, still reverts `Borrow position not found` for an unknown source token, a repeated message cannot pay twice, and the result matches the PoC's own destEid-2 path |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed router. "Go to the fix" stops on the comparison that now finds the row
without `destEid`.

## How to reproduce

```bash
cd 58394-h-25-incorrect-desteid-value-in-handleliquidationsuccess-pr_exp
forge test -vv
```

`test_exploit_escrow_stuck` asserts 500 left in the router and 500 paid only by the control. `test_control_pays_the_escrow` asserts the fixed lookup pays 500 and leaves the router empty. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58394-h-25-incorrect-desteid-value-in-handleliquidationsuccess-pr.md
- Sherlock issue 979: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/979
- Stuck-funds writeup: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/328
- Audited lines: https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/713372a1ccd8090ead836ca6b1acf92e97de4679/Lend-V2/src/LayerZero/CrossChainRouter.sol#L443

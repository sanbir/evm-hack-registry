# LEND: cross-chain liquidation seizes collateral and never repays the debt

> **Vulnerability classes:** `vuln/logic/liquidation-logic`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58373-h-4-cross-chain-liquidation-uses-incorrect-ltoken-address-pr.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Liquidator receives 1000 collateral. The 800 debt stays open |
| **Vulnerable contract** | `CrossChainRouter._handleLiquidationSuccess` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model of the Chain B router · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Chain A lToken used to find a Chain B borrow |

## TL;DR

Liquidation seizes collateral, then the success handler looks up `payload.destlToken`. That address is the Chain A lToken. Chain B's `lTokenToUnderlying` does not know it, `findCrossChainCollateral` misses the borrow, and the debt is not reduced. The liquidator keeps 1000 collateral while 800 of debt remains.

## Background

Sherlock's May 2025 LEND contest, issue 308, judged high. `_executeLiquidationCore` correctly translates the collateral to the Chain A lToken before the seize message. `_handleLiquidationSuccess` then uses that same `destlToken` to find the borrow on Chain B. The position was stored under the Chain B lToken, so the lookup fails and repayment is skipped. The fix looks up Chain B's lToken from `payload.srcToken`.

## The vulnerable code

```solidity
address underlying = lendStorage.lTokenToUnderlying(payload.destlToken); // @> VULN
```

`destlToken` is the Chain A market. The mapping on Chain B only has the Chain B lToken, so `underlying` is the zero address and the later find returns false.

```diff
- address underlying = lendStorage.lTokenToUnderlying(payload.destlToken);
- (bool found,) = findCrossChainCollateral(sender, underlying, currentEid, 0, payload.destlToken, payload.srcToken);
+ address lToken = underlyingToLToken[payload.srcToken];
+ (bool found,) = findCrossChainCollateral(sender, payload.srcToken, srcEid, currentEid, lToken, payload.srcToken);
```

## Root cause

The token address that identifies the collateral on Chain A is reused as if it identified the borrow market on Chain B. The two deployments do not share addresses.

## Preconditions

- The borrower has a cross-chain position: collateral recorded on Chain B under the Chain B lToken, debt still open.
- A liquidation seizes the collateral and sends a success payload whose `destlToken` is the Chain A lToken.

## Attack walkthrough

1. The position is seeded with 1000 collateral and 800 debt. Only the Chain B lToken is registered.
2. `liquidate` transfers the 1000 collateral to the liquidator.
3. The success handler calls `lTokenToUnderlying` with the Chain A lToken and gets address zero.
4. The find misses. The handler returns before clearing debt. Debt is still 800.

## Diagrams

```mermaid
flowchart TD
    A["Borrower has 1000 collateral and 800 debt on Chain B"] --> B["Liquidation seizes the collateral"]
    B --> C["Success payload carries the Chain A lToken"]
    C --> D["VULN: Chain B looks up that lToken"]
    D --> E["findCrossChainCollateral returns not found"]
    E --> F["Liquidator keeps 1000 and the 800 debt stays open"]
    C --> G["Control looks up the Chain B lToken"]
    G --> H["Control clears the debt after the seize"]
```

## Impact

The liquidator holds 1000 collateral and the protocol still records 800 of unpaid debt. The position is undercollateralized. Repeating this leaves borrows that can no longer be covered by the collateral that was already seized. The control, which resolves the Chain B lToken, sets the debt to 0 after the same seize.

## Remediation

In the success handler, derive Chain B's lToken from `payload.srcToken` and pass that address to `findCrossChainCollateral`, along with the source and current endpoint ids. Do not pass `payload.destlToken`.

## Fix

**Find the Chain B borrow by the lToken of payload.srcToken, not the Chain A destlToken.**
`_handleLiquidationSuccess` resolves Chain B's lToken with
`lendStorage.underlyingTolToken(payload.srcToken)` and passes that lToken and `payload.srcToken`
to `findCrossChainCollateral`. The PoC's `LendStorage` only had the forward map, so it gains the
reverse `underlyingTolToken` map that LEND's own `LendStorage` keeps (a new mapping, filled by
`setUnderlying`). Nothing else changes: the router's storage layout and interface, the seize and
the `Exploit` are as before.

```diff
 contract LendStorage {
     mapping(address => address) public lTokenToUnderlying;
-
+    mapping(address => address) public underlyingTolToken; // FIX: reverse map, as LEND's LendStorage keeps
     function setUnderlying(address lToken, address underlying) external {
         lTokenToUnderlying[lToken] = underlying;
+        underlyingTolToken[underlying] = lToken; // FIX
     }
 }
 
     function _handleLiquidationSuccess(Payload memory payload) private {
-        address underlying = lendStorage.lTokenToUnderlying(payload.destlToken); // @> VULN: destlToken is the Chain A lToken, which Chain B does not map
-        // FIX: look up Chain B's lToken from payload.srcToken and match srcEid/currentEid
+        address lToken = lendStorage.underlyingTolToken(payload.srcToken); // FIX: Chain B's lToken for the borrowed asset
+        // FIX: match the borrow on payload.srcToken and Chain B's lToken, never the Chain A destlToken
         (bool found,) = findCrossChainCollateral(
-            payload.sender, underlying, currentEid, 0, payload.destlToken, payload.srcToken
+            payload.sender, payload.srcToken, currentEid, 0, lToken, payload.srcToken
         ); // S5
         if (!found) return;
         debt[payload.sender] = 0;
```

**Why it stops the exploit.** The harm is the seize without repayment: 1000 collateral leaves the
router while the 800 debt stays open, because the handler searched for the borrow under the Chain A
lToken. With the fix the handler looks up the borrowed asset's Chain B lToken, finds the position
and sets the debt to 0 in the same call that seized the collateral. The run's check that the debt
is still 800 (`require(debtLeft == debtBefore && debtLeft == DEBT, "debt repaid")`) reverts with
`debt repaid`, the whole run is rolled back and the liquidator holds 0 COLL. Calling `liquidate`
directly on the patched router transfers the 1000 collateral and leaves the debt at 0.

**Provenance.** The recommendation in [Sherlock issue 308](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/308)
(labelled Sponsor Confirmed, Will Fix): replace `lTokenToUnderlying(payload.destlToken)` with
`underlyingTolToken(payload.srcToken)` and match on that lToken and `payload.srcToken`. Sherlock's
bot lists the protocol's fix as commit `9149a86` in `tenfinance/Lend-V2`, but that repository is
not public, so the shipped code could not be checked. The recommendation also switches the eid
arguments to the message's `srcEid` and `currentEid`; this PoC's payload carries no `srcEid` and
its position is recorded under `currentEid`, so those arguments are left as they are. The diff
and Remediation above include that eid change; the patch here does not need it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58373-h-4-cross-chain-liquidation-uses-incorrect-ltoken-address-pr.sol](patch/src/test/58373-h-4-cross-chain-liquidation-uses-incorrect-ltoken-address-pr.sol);
[test/58373-h-4-cross-chain-liquidation-uses-incorrect-ltoken-address-pr_patch.sol](test/58373-h-4-cross-chain-liquidation-uses-incorrect-ltoken-address-pr_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_seize_without_repayment` (control, original code) | PASS: liquidator holds 1000 collateral, debt stays 800, repayment not applied |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `debt repaid`; liquidator holds 0, router keeps 1000; a direct `liquidate` then seizes 1000 and leaves debt 0 |
| `test_patched_successHandlerFindsChainBBorrow` (functionality) | PASS: both map directions are set, the Chain A lToken stays unmapped, the position is found by the Chain B lToken, liquidation clears the debt |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed router. "Go to the fix" stops on the lookup of Chain B's lToken from
`payload.srcToken`.

## How to reproduce

```bash
cd 58373-h-4-cross-chain-liquidation-uses-incorrect-ltoken-address-pr_exp
forge test -vv
```

`test_exploit_seize_without_repayment` asserts debt stays 800, the liquidator received 1000, and repayment did not run. `test_control_chain_b_ltoken_repays` asserts the corrected lookup clears the debt. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58373-h-4-cross-chain-liquidation-uses-incorrect-ltoken-address-pr.md
- Sherlock issue 308: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/308
- Blamed line: https://github.com/sherlock-audit/2025-05-lend-audit-contest-sylvarithos/blob/551944cd87d138620b89c11674a92f1dcbe0efbe/Lend-V2/src/LayerZero/CrossChainRouter.sol#L445

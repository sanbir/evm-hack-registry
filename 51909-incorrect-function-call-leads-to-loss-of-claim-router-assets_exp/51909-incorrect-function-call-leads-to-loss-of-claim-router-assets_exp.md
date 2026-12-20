# Repay pulls claim-router assets instead of returning them

> **Vulnerability classes:** vuln/logic/wrong-call · vuln/defi/claim-router

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51909-incorrect-function-call-leads-to-loss-of-claim-router-assets.md -->
<!-- date: 1970-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A 30 WETH debt repay leaves 60 WETH on the blueprint. The claim router loses the 30 WETH that should have been sent to it |
| **Vulnerable contract** | `Connector._repayTokenToClaimRouter` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 1970-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Repay calls `requestTokenFromClaimRouter` instead of `repayTokenToClaimRouter` |

```mermaid
flowchart TD
    A["Blueprint holds 30 WETH and owes 30 WETH"] --> B["repayConcreteDebt clears the debt"]
    B --> C["Allowance is raised as if the router would pull"]
    C --> D["VULN requestTokenFromClaimRouter pulls 30 more"]
    D --> E["Blueprint holds 60 WETH and the router holds 0"]
    B --> F["Control calls repayTokenToClaimRouter"]
    F --> G["Blueprint holds 0 and the router holds 60"]
```

## TL;DR

`FundsRequesterConnector._repayTokenToClaimRouter` looks up the earn claim router, raises its allowance, and then calls `requestTokenFromClaimRouter`. That call transfers tokens from the router to the blueprint.

The blueprint already holds the 30 WETH protection payout and owes 30 WETH. After the buggy repay the debt is 0, the router has lost its 30 WETH reserve, and the blueprint holds 60 WETH. The finding's proof supplies that 60 onward. The same repay that calls `repayTokenToClaimRouter` leaves the blueprint at 0 and the router at 60.

The finding has no month, so the date marker is 1970-01.

## The vulnerable code

```solidity
function _repayTokenToClaimRouter(address claimRouter, address asset, uint256 amount) internal {
    amountWord = amount;
    _increaseAllowanceIfNecessary(claimRouter, asset, amount);
    allowanceWord = token.allowance(address(this), claimRouter);
    // @> VULN: repay calls request and pulls assets out of the claim router
    funds.requestTokenFromClaimRouter(asset, amount);
    heldAfter = token.balanceOf(address(this));
}
```

## Impact

The borrower clears a 30 WETH concrete debt and is credited 60 WETH. The claim router pays the extra 30 WETH. An honest repay would have delivered the blueprint's 30 WETH to the router.

## Fix

**Call repayTokenToClaimRouter instead of requestTokenFromClaimRouter.** `_repayTokenToClaimRouter` now calls `funds.repayTokenToClaimRouter(asset, amount)`. Storage layout and the external interface are unchanged. This is the fix Halborn recommended and the Concrete team shipped as recommended ([AuditVault finding 51909](https://github.com/Auditware/AuditVault/blob/main/findings/51909-incorrect-function-call-leads-to-loss-of-claim-router-assets.md); remediation commit `cb3429119651a43f0e189a11cb9c7cdf88495e23`).

```diff
         allowanceWord = token.allowance(address(this), claimRouter);
-        // @> VULN: repay calls request and pulls assets out of the claim router
-        funds.requestTokenFromClaimRouter(asset, amount);
+        // FIX: repay pushes the blueprint's tokens to the claim router
+        funds.repayTokenToClaimRouter(asset, amount);
```

**Why it stops the exploit.** The repay still clears the 30 WETH debt, but it now sends the blueprint's 30 WETH to the claim router. `heldAfter` is 0 and the router holds 60 WETH. `run()` then requires `heldAfter == 60 ether` and reverts with `not 60`, so the sink is never credited.

**Provenance.** Halborn's recommendation is to invoke `repayTokenToClaimRouter` in the mentioned functions. The finding records that Concrete fixed the issue as recommended. The `Blueprint-Finance/sc_spokes-v1` repository and commit `cb34291` now return 404, so this patch applies that documented call change on the PoC's `Connector`. `ConnectorFixed` is left as the original control.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/51909-incorrect-function-call-leads-to-loss-of-claim-router-assets.sol](patch/src/test/51909-incorrect-function-call-leads-to-loss-of-claim-router-assets.sol); [test/51909-incorrect-function-call-leads-to-loss-of-claim-router-assets_patch.sol](test/51909-incorrect-function-call-leads-to-loss-of-claim-router-assets_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_repay_credits_60` (control, original code) | PASS: blueprint holds 60 WETH, debt cleared, router drained, 60 credited to the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not 60`; the deploy inside `run()` is rolled back |
| `test_patched_repayForwardsThirtyToRouter` (honest repay) | PASS: blueprint left at 0, router holds 60 WETH, `repaid` is 30, `requested` is 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed Connector. "Go to the fix" stops on the `repayTokenToClaimRouter` call that sends 30 WETH to the router.

## How to reproduce

```bash
cd 51909-incorrect-function-call-leads-to-loss-of-claim-router-assets_exp
forge test -vv
```

`test_exploit_repay_credits_60` asserts a blueprint balance of 60 WETH, a cleared debt, and an empty router. `test_control_repay_forwards_30` asserts the blueprint is left at 0 and the router holds 60 WETH.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/51909-incorrect-function-call-leads-to-loss-of-claim-router-assets.md
- Halborn report: Concrete Spokes V1

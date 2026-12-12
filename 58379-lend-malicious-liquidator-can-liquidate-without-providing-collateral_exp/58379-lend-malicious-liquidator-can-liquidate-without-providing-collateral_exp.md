# LEND (Lend-V2): cross-chain liquidator seizes collateral without providing repayment

> **Vulnerability classes:** vuln/theft · vuln/logic · vuln/cross-chain
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the Chain-B cross-chain liquidation entry-point and its internal helpers are reproduced **verbatim** (marked `@>`) with faithful minimal doubles for LendStorage, the Lendtroller seize math, the Chain-A seize handler and the LayerZero transport; local deploy, no fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/636 -->

## Root cause

In [`Lend-V2/src/LayerZero/CrossChainRouter.sol`](https://github.com/sherlock-audit/2025-05-lend-audit-contest/blob/main/Lend-V2/src/LayerZero/CrossChainRouter.sol#L172-L192), the Chain-B (debt chain) liquidation entry-point validates the borrower's position and immediately calls `_executeLiquidation`, which dispatches a collateral-seize message to Chain A — but it never transfers or escrows the repayment token from the liquidator. The vulnerable lines, reproduced verbatim:

```solidity
    function liquidateCrossChain(
        ...
    ) external {
        LendStorage.LiquidationParams memory params = LendStorage.LiquidationParams({
            ...
        });

        _validateAndPrepareLiquidation(params);
@>      _executeLiquidation(params);
    }
```

The seize on Chain A executes as an **independent** LayerZero message and hands the borrower's collateral to the liquidator. The return `LiquidationSuccess` message then tries to pull the repayment from the liquidator on Chain B via `transferFrom` — if the liquidator never approved, that message reverts forever while the Chain-A seize is already committed. Net effect: the liquidator receives the liquidatee's collateral for free and the borrower's debt is never deducted.

## Why it's exploitable here

Following the finding's flow with the reproduction's concrete values:

1. A borrower has `100e18` of outstanding cross-chain debt on Chain B, with `50e18` of collateral seizable on Chain A. The 50% close factor bounds a single liquidation to `repayAmount = 50e18`.
2. The malicious liquidator holds **no** borrow token and grants **no** approval, then calls the verbatim `liquidateCrossChain(borrower, 50e18, ...)`. Validation passes; `_executeLiquidation` dispatches the seize to Chain A without escrowing anything.
3. Chain A seizes the collateral, withholds the 2.8% protocol share, and transfers the `48.6e18` liquidator share to the liquidator.
4. The returning `LiquidationSuccess` repayment `transferFrom` reverts (no approval), so that independent Chain-B message is stuck forever — the borrower's `100e18` debt is never deducted.
5. The liquidator walks away with `48.6e18` of the liquidatee's collateral, paid `0`, and the position remains fully indebted — a direct drain.

## Attack path

```mermaid
flowchart TD
  S0["Seed the borrower's debt"]
  S1["Build the liquidation params"]
  S2["Liquidate with no repayment escrow"]
  S3["Bound repay by close factor"]
  S4["Dispatch seize to Chain A"]
  H["Collateral seized for free; borrower debt never deducted"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xaf38a9c5…`:

1. **L55** — 18-decimal collateral and debt tokens: Setup: MiniToken declares the 18-decimal collateral and borrowed-underlying doubles used across both chains for the seize and the repayment.
2. **L246** — Seed the borrower's debt: Setup: the harness seeds the borrower's 100e18 outstanding debt into Chain B's debt book, the amount an honest liquidation would deduct.
3. **L266** — Build the liquidation params: The verbatim liquidateCrossChain packs borrower, repayAmount and collateral into LiquidationParams, with borrowedlToken resolved during validation.
4. **L270** — Liquidate with no repayment escrow: Root cause: _executeLiquidation dispatches the collateral seize to the source chain without ever transferring or escrowing the repayment token from the liquidator.
5. **L324** — Bound repay by close factor: _prepareLiquidationValues accrues interest and applies the 50% close factor to bound repayAmount, still pulling no repayment from the liquidator.
6. **L371** — Dispatch seize to Chain A: _send encodes the seize payload and forwards it to Chain A as an independent message, so the collateral is seized while the liquidator escrows nothing.

## Fix

**Escrow the liquidator's repayment before dispatching the cross-chain seize.** `liquidateCrossChain`
now pulls `repayAmount` of the borrowed asset from the liquidator into the router before
`_executeLiquidation` sends the seize message to Chain A, and the `LiquidationSuccess` handler
repays from that escrow instead of pulling from the liquidator a second time. No state variable,
function signature or other code path changes.

```diff
         _validateAndPrepareLiquidation(params);
-        _executeLiquidation(params); // @> VULN: liquidation is executed (collateral-seize dispatched to the source chain) with NO transfer/escrow of the repayment token from the liquidator (msg.sender)
+        MiniToken(borrowedAsset).transferFrom(msg.sender, address(this), repayAmount); // FIX: escrow the repayment before the seize is dispatched
+        _executeLiquidation(params);
     }
```

```diff
     function deliverLiquidationSuccess(bytes calldata payload) external {
-        (uint256 amount,,, address sender,, address liquidator,,) =
+        (uint256 amount,,, address sender,,,,) =
             abi.decode(payload, (uint256, uint256, uint256, address, address, address, address, uint8));
 
-        // Transfer tokens from the liquidator to the contract (repayment).
-        borrowToken.transferFrom(liquidator, address(this), amount);
+        // FIX: the repayment was escrowed in liquidateCrossChain; repay from it
+        // instead of pulling it from the liquidator a second time.
 
-        // Only reached on a successful pull: deduct the borrower's debt.
+        // Deduct the borrower's debt (the escrow already holds the repayment).
         borrowerDebt[sender] -= amount;
     }
```

(The comment block above `deliverLiquidationSuccess` is updated to match; see
[patch/fix.diff](patch/fix.diff).)

**Why it stops the exploit.** The attack relies on the Chain-A seize being dispatched while the
repayment is only collected later, by a separate message the liquidator can make fail. With the
fix the repayment has to be in the router before any seize message exists. The exploit holds no
BRW and approved nothing, so the escrow `transferFrom` underflows on the zero allowance
(Panic 0x11) and `liquidateCrossChain` reverts: no seize is sent, Chain A keeps its 50e18 COL, the
liquidator gets 0 instead of 48.6e18, and the borrower's 100e18 debt stays in place. Because the
repayment is already escrowed, the `LiquidationSuccess` message no longer depends on the
liquidator's allowance and always deducts the debt.

**Provenance.** The auditors' mitigation is to escrow the liquidator's repayment before the
liquidation starts. The Sherlock issue
([#636](https://github.com/sherlock-audit/2025-05-lend-audit-contest-judging/issues/636), Sponsor
Confirmed) links the team's fix, commit `8df0853` in `tenfinance/Lend-V2`, but that repository is
private, so the shipped diff could not be read; this patch implements the recommendation. The issue
also points out that the `LiquidationFailure` path already refunds the liquidator from the router's
own balance, which presumes such an escrow. Leaving the `transferFrom` in the success handler would
charge an honest liquidator twice, so the handler repays from the escrow.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58379-lend-malicious-liquidator-can-liquidate-without-providing-collateral.sol](patch/src/test/58379-lend-malicious-liquidator-can-liquidate-without-providing-collateral.sol);
[test/58379-lend-malicious-liquidator-can-liquidate-without-providing-collateral_patch.sol](test/58379-lend-malicious-liquidator-can-liquidate-without-providing-collateral_patch.sol)
runs the same `Exploit` against it.

```bash
cd 58379-lend-malicious-liquidator-can-liquidate-without-providing-collateral_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_liquidateWithoutProvidingCollateral` (control, original code) | PASS: liquidator receives 48.6e18 COL, pays 0, borrower debt stays 100e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with Panic 0x11; liquidator 0 COL, Chain A keeps 50e18 COL, no seize message, debt 100e18 |
| `test_patched_honestLiquidationRepaysOnceAndDeductsDebt` (honest liquidator) | PASS: 50e18 BRW escrowed once, 48.6e18 COL received, `LiquidationSuccess` lowers the debt from 100e18 to 50e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed router. "Go to the fix" stops on the new escrow pull in
`liquidateCrossChain`, the call that now reverts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58379-lend-malicious-liquidator-can-liquidate-without-providing-collateral_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **liquidate with no approval, receive 48.6e18 of the liquidatee's collateral for free while the borrower's 100e18 debt is never deducted**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

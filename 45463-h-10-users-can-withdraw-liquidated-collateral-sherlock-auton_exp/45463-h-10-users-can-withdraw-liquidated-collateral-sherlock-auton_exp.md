# Autonomint: a Type-2 liquidated borrower can still withdraw its collateral

> **Vulnerability classes:** liquidation-logic · direct-drain · missing-state-update
>
> **Reproduction:** deploys the REAL audited Autonomint protocol (the full
> `Core_logic` + `lib` set at Sherlock snapshot
> `0d324e04d4c0ca306e1ae4d4c65f0cb9d681751b`) with minimal real doubles only for the
> opaque external venues (Ionic lending, WETH, Synthetix, RedStone oracle) and the
> repo's own `EndpointV2Mock` LayerZero stack. No mainnet fork.

<!-- source-auditvault: https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/696 -->
<!-- date: 2024-11 -->

## Root cause

`borrowLiquidation.liquidationType2` (used when the position is hedged with a 1x
Synthetix short instead of being covered by the CDS) omits every state change that
`liquidationType1` performs. Critically it never sets `depositDetail.liquidated = true`
and never calls `treasury.updateDepositDetails`.

The withdraw path guards on exactly that flag:

```solidity
// lib/BorrowLib.sol  (withdraw)
if (depositDetail.liquidated) revert IBorrowing.Borrow_AlreadyLiquidated();
```

After a Type-1 liquidation this guard blocks the borrower. After a Type-2 liquidation
the flag is still `false`, so the borrower can withdraw collateral that was already
seized — the withdrawn collateral is taken from other borrowers' deposits.

Vulnerable source: [`src/Core_logic/borrowLiquidation.sol`](src/Core_logic/borrowLiquidation.sol) (`liquidationType2`).

## Exploit walkthrough (real numbers)

1. Seed the CDS with 6,000 USDT so a borrow can be opened.
2. A borrower deposits **1 ETH** at $1,000 and borrows ~800 USDa.
3. The admin liquidates the borrower via **`LiquidationType.TWO`** (opens the Synthetix
   short). `getBorrowing(...).liquidated` is asserted to still be **`false`**.
4. The borrower calls `withDraw` and the treasury pays **0.505 ETH** of collateral to a
   fresh EOA — despite the position having been liquidated.

`test/…_exp.sol` asserts the liquidated borrower's payout balance strictly increases and
that the treasury collateral is drained.

```mermaid
sequenceDiagram
    participant B as Borrower
    participant Adm as Admin
    participant BL as borrowLiquidation
    participant T as Treasury
    B->>T: deposit 1 ETH (borrow 800 USDa)
    Adm->>BL: liquidate TYPE-2 (Synthetix short)
    Note over BL: liquidated flag NOT set
    B->>T: withDraw(index)
    T-->>B: 0.505 ETH collateral (already liquidated!)
```

## Fix

**Mark a Type-2 liquidated position as liquidated and store it in the Treasury.**
`liquidationType2` now sets `depositDetail.liquidated = true` and writes the deposit back with
`treasury.updateDepositDetails`, the same two steps `liquidationType1` performs. No other
function changes, and no state variable or interface changes.

```diff
         uint128 ratio = BorrowLib.calculateEthPriceRatio(depositDetail.ethPriceAtDeposit, currentEthPrice);
         require(ratio <= 8000, "You cannot liquidate, ratio is greater than 0.8");
 
+        // FIX: mark the position liquidated and store it, as liquidationType1 does,
+        // so BorrowLib.withdraw reverts with Borrow_AlreadyLiquidated for this index
+        depositDetail.liquidated = true;
+        treasury.updateDepositDetails(user, index, depositDetail);
+
         uint256 amount = BorrowLib.calculateHalfValue(depositDetail.depositedAmountInETH);
```

**Why it stops the exploit.** The attack relies on the position still reading as active after
the Type-2 liquidation. With the fix, `getBorrowing(...).liquidated` is `true` straight after
`liquidate(..., LiquidationType.TWO)`. A `withDraw` by the borrower then reverts in
`BorrowLib.withdraw` with `Borrow_AlreadyLiquidated`, so the Treasury keeps its 0.5 ETH. On the
original code that withdrawal paid 0.505 ETH to the borrower's payout address. The Playground
run has its own check that needs the bug (`require(!liquidatedFlag)`). On the patched code that
check reverts with `type2 unexpectedly marked liquidated` before the withdrawal, so the payout
address gets nothing. A second liquidation of the same index is now refused with
`Already Liquidated`, the guard both liquidation types already had.

**Provenance.** The fix follows the finding's recommendation
([Sherlock #696](https://github.com/sherlock-audit/2024-11-autonomint-judging/issues/696)):
"perform the appropriate state changes when `liquidationType2` gets called". Its stated root
cause is that `depositDetail.liquidated` is never set. Autonomint confirmed the issue ("Will
Fix"), and the judging thread links the fix as `Autonomint/Blockchain` PR 15. That repository
is private, so the shipped code could not be read and this patch is not claimed to be it. The
patch applies only the part that removes the stated root cause, copied from `liquidationType1`
(set the flag, store the deposit). It does not change the other totals `liquidationType1`
updates (omnichain and collateral volumes, CDS amounts): the report does not say how a
Synthetix-hedged liquidation should move them. The patched copies live under `patch/src/`, so
their relative imports are re-pointed at the original sources (`../src/...` and `../interface/...`
become root-relative `src/...` paths). Those import lines change no code. In the patched copy
of the PoC, the only import that changes target is `BorrowLiquidation`, which now resolves to the
patched contract.

**Verified with Foundry.** The patched contract is
[patch/src/src/Core_logic/borrowLiquidation.sol](patch/src/src/Core_logic/borrowLiquidation.sol),
and the patched copy of the PoC that deploys it is
[patch/src/test/45463-h-10-users-can-withdraw-liquidated-collateral-sherlock-auton.sol](patch/src/test/45463-h-10-users-can-withdraw-liquidated-collateral-sherlock-auton.sol).
[test/45463-h-10-users-can-withdraw-liquidated-collateral-sherlock-auton_patch.sol](test/45463-h-10-users-can-withdraw-liquidated-collateral-sherlock-auton_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `testType2LiquidatedUserStillWithdrawsCollateral` (control, original code) | PASS: `liquidated` is still `false` after the Type-2 liquidation; the borrower withdraws, and the Treasury's ETH goes from 0.5 ETH to 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `type2 unexpectedly marked liquidated`; the payout address gains 0 |
| `test_patched_liquidatedBorrowerCannotWithdraw` (the harm) | PASS: after a Type-2 liquidation `withDraw` reverts with `Borrow_AlreadyLiquidated`; the Treasury keeps 0.5 ETH |
| `test_patched_type2LiquidationStillRunsOnce` (liquidation still works) | PASS: the Synthetix hedge opens; liquidating the same index again reverts with `Already Liquidated` |
| `test_patched_healthyBorrowerStillWithdraws` (honest withdrawal) | PASS: a borrower who was not liquidated repays and gets 0.505 ETH back |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `liquidate` call, where the
patched `liquidationType2` now records the liquidation. `BorrowLiquidation` has no source view
on this page, so the change itself is in the "View the fix" dialog.

## Reproduction

```bash
_shared/run-poc/run_poc.sh 45463-h-10-users-can-withdraw-liquidated-collateral-sherlock-auton_exp -vvvvv
```

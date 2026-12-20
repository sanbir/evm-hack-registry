# Peapods: removeLeverage with a slippage floor leaves 75 borrowed tokens in the manager

> **Vulnerability classes:** `vuln/dos/frozen-funds` · `vuln/defi/slippage`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/52751-h-6-leveragemanager-remove-leverage-will-lead-to-stuck-token.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 75 borrowed tokens stuck in `LeverageManager` |
| **Vulnerable contract** | `LeverageManager.removeLeverage` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-01 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Post-swap surplus ignored when `podSwapAmtOutMin` is set |

## TL;DR

Removing leverage holds 100 borrowed tokens and needs 120 to repay the flash loan. The user sets `_podSwapAmtOutMin` to 95 so the exact-out swap cannot be pushed to the full pod balance. The swap delivers 95, the repay takes 120, and 75 borrowed tokens are left in the manager. `_borrowAmtRemaining` is computed from the pre-swap 100, so it is 0 and the user is paid nothing. The control sends the post-repay balance and the user receives 75.

## Background

Sherlock contest 2025-01-peapods-finance, issue H-6, found by pkqs90, X77, ZoA, and elolpuer. `_swapPodForBorrowToken` calls `swapV2SingleExactOut` with `_podSwapAmtOutMin` when that argument is non-zero, instead of the exact shortfall. `_removeLeveragePostCallback` then sets the refund to zero whenever the pre-swap paired balance is below the repay.

## The vulnerable code

```solidity
_dexAdapter.swapV2SingleExactOut(
    _pod, _targetToken, _podAmt, _podSwapAmtOutMin == 0 ? _targetNeededAmt : _podSwapAmtOutMin, address(this)
);
require(borrowToken.transfer(flashSource, repayAmount), "repay");
// @> VULN: surplus borrowed tokens from the slippage swap are not included, so they stay in the manager
borrowAmtRemaining = pairedAmtReceived > repayAmount ? pairedAmtReceived - repayAmount : 0;
```

## Root cause

The refund uses `_pairedAmtReceived`, the balance from before the swap. The slippage swap's extra output is invisible to that subtraction, and nothing else transfers `balanceOf(address(this))` after the repay.

## Preconditions

- The position redeem leaves 100 pTKN and 100 borrowed tokens in the manager.
- The flash repay is 120, so a swap is required.
- The user sets `_podSwapAmtOutMin` to 95. The pool can fill an exact output of 95 at one-to-one.

## Attack walkthrough

1. 100 borrowed tokens and 100 pTKN are approved to the manager. The DEX holds 95 borrowed tokens.
2. `removeLeverage` pulls both balances.
3. The swap requests 95, not the 20 token shortfall.
4. The DEX sends 95. The manager holds 195 borrowed tokens.
5. 120 is repaid. 75 remains.
6. `borrowAmtRemaining` is 0. The user receives none of the 75.

## Diagrams

```mermaid
flowchart TD
    A["Manager holds 100 borrowed tokens and needs 120"] --> B["User sets minOut to 95"]
    B --> C["Exact-out swap delivers 95"]
    C --> D["Repay takes 120 and 75 is left"]
    D --> E["VULN sets borrowAmtRemaining to 0"]
    E --> F["75 borrowed tokens stay in the manager"]
    D --> G["Control transfers the post-repay balance"]
    G --> H["User receives 75"]
```

## Impact

The position owner is short 75 borrowed tokens that the swap produced above the 20 token need. They sit in `LeverageManager` with no refund. The flash source did receive its 120. The control returns the 75 to the user and leaves the manager empty.

## Remediation

After the repay, transfer `borrowToken.balanceOf(address(this))` to the position owner. Do not derive the refund only from the pre-swap paired amount.

## Fix

**Count the swap output when computing leftover borrowed tokens.** `_swapPodForBorrowToken`
now returns the borrowed tokens the swap actually delivered, and `removeLeverage` adds that
amount to `pairedAmtReceived` before computing `borrowAmtRemaining`. Storage layout and the
external `removeLeverage` interface are unchanged. This is the leftover accounting Peapods
shipped ([commit 5289585](https://github.com/peapodsfinance/contracts/commit/5289585561405706bf4933dab5a8a7a246b520ec)).

```diff
-    ) internal returns (uint256 _podRemainingAmt) {
+    ) internal returns (uint256 _podRemainingAmt, uint256 _borrowReceived) {
         IDexAdapter _dexAdapter = IDexAdapter(IDecentralizedIndex(_pod).DEX_HANDLER());
         uint256 _balBefore = IERC20Like(_pod).balanceOf(address(this));
+        uint256 _borrowBefore = IERC20Like(_targetToken).balanceOf(address(this));
         IERC20Like(_pod).safeIncreaseAllowance(address(_dexAdapter), _podAmt);
         _dexAdapter.swapV2SingleExactOut(
             _pod, _targetToken, _podAmt, _podSwapAmtOutMin == 0 ? _targetNeededAmt : _podSwapAmtOutMin, address(this)
         );
+        _borrowReceived = IERC20Like(_targetToken).balanceOf(address(this)) - _borrowBefore;
         _podRemainingAmt = _podAmt - (_balBefore - IERC20Like(_pod).balanceOf(address(this)));
     }
 ...
         if (pairedAmtReceived < repayAmount) {
-            podAmtRemaining = _swapPodForBorrowToken(
+            uint256 borrowReceived;
+            (podAmtRemaining, borrowReceived) = _swapPodForBorrowToken(
                 address(pod), address(borrowToken), podAmt, repayAmount - pairedAmtReceived, podSwapAmtOutMin
             );
+            pairedAmtReceived += borrowReceived;
         }
         require(borrowToken.transfer(flashSource, repayAmount), "repay");
-        // @> VULN: surplus borrowed tokens from the slippage swap are not included, so they stay in the manager
+        // FIX: leftover includes the swap output, so surplus borrowed tokens return to the user
         borrowAmtRemaining = pairedAmtReceived > repayAmount ? pairedAmtReceived - repayAmount : 0;
```

**Why it stops the exploit.** The minOut-95 swap still delivers 95 borrowed tokens, so the
manager holds 195 before the repay. `pairedAmtReceived` is now 195 rather than the pre-swap
100, so after the 120 repay `borrowAmtRemaining` is 75 and those tokens go to the caller. The
manager keeps 0. The run's `require(stuck == 75 ether, "stuck")` then reverts, and the same
`removeLeverage` call against the patched manager returns 75 to the user.

**Provenance.** Sherlock marked H-6 Will Fix; the sponsor pointed at
[commit 5289585](https://github.com/peapodsfinance/contracts/commit/5289585561405706bf4933dab5a8a7a246b520ec).
In that commit `_swapPodForBorrowToken` returns `_targetReceivedAmt`,
`_acquireBorrowTokenForRepayment` returns `_borrowAmtReceived`, and
`_removeLeveragePostCallback` does `_pairedAmtReceived += _borrowAmtAcquired` before
`_borrowAmtRemaining = _pairedAmtReceived - _repayAmount`. The same commit also dropped
`_podSwapAmtOutMin` and switched the swap to `swapV2Single`; this patch keeps the PoC's
exact-out + minOut path and applies only the leftover accounting. The finding's
recommendation was to transfer the remaining borrow tokens to the user.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/52751-h-6-leveragemanager-remove-leverage-will-lead-to-stuck-token.sol](patch/src/test/52751-h-6-leveragemanager-remove-leverage-will-lead-to-stuck-token.sol);
[test/52751-h-6-leveragemanager-remove-leverage-will-lead-to-stuck-token_patch.sol](test/52751-h-6-leveragemanager-remove-leverage-will-lead-to-stuck-token_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_75_borrow_tokens_stuck` (control, original code) | PASS: 75 stuck in the manager, user received 0, flash repaid 120 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stuck`; replayed `removeLeverage` returns 75, manager holds 0, flash repaid 120 |
| `test_patched_removeLeverageReturnsLeftoverAndPods` (functionality) | PASS: minOut 0 swaps the 20 shortfall and returns 80 unused pods; minOut 95 returns 75 borrowed tokens and 5 unused pods |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the leftover calculation that
now sees the 195 paired total and returns 75.

## How to reproduce

```bash
cd 52751-h-6-leveragemanager-remove-leverage-will-lead-to-stuck-token_exp
forge test -vv
```

`test_exploit_75_borrow_tokens_stuck` asserts 75 in the manager, 0 returned to the user, and 120 repaid. `test_control_returns_the_slippage_surplus` asserts the user receives 75. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/52751-h-6-leveragemanager-remove-leverage-will-lead-to-stuck-token.md
- Sherlock issue: https://github.com/sherlock-audit/2025-01-peapods-finance-judging/issues/446

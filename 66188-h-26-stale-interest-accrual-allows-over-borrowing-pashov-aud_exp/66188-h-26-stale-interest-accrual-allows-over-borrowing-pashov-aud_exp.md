# Regnum Aurum: a borrow is checked before interest accrues and the position exceeds its 100 token cap

> **Vulnerability classes:** vuln/logic/incorrect-order-of-operations · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66188-h-26-stale-interest-accrual-allows-over-borrowing-pashov-aud.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1 rTKN is borrowed after the stale debt reads 99. Accrual then puts the position above the 100 rTKN cap |
| **Vulnerable contract** | `LendingPool._borrow` |
| **Attacker EOA** | `0x0000000000000000000000000000000000661881` (the borrower) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Collateral validation uses the pre-accrual usage index |

## TL;DR

`_borrow` calls `_validateBorrow` before `updateReserveState`. With `usageIndex` still 1e18, 99 ether of scaled debt plus a 1 ether borrow is not above the 100 ether cap, so the check passes. One second of interest then moves the index to 1060606060606060606. The old debt is worth 104.999... ether before the new borrow is added, and `getPositionDebt` ends above 100 ether. The pool still transfers the 1 rTKN. Accruing first makes the same borrow revert and transfers nothing.

## Background

Pashov Audit Group's 6 May 2025 Regnum Aurum review, finding H-26. `ReserveLibrary.updateReserveInterests` accrues with `block.timestamp - lastUpdateTimestamp`. The review's example is a 99 token stale debt against a 100 token maximum that becomes about 105 after interest and 106 after the extra borrow.

## The vulnerable code

```solidity
function _borrow(uint256 amount) external {
    // @> VULN: collateral is checked on the stale usage index, then interest accrues
    _validateBorrow(amount);
    updateReserveState();
    scaledDebt[msg.sender] += amount * 1e18 / usageIndex;
    borrowed = amount;
    asset.transfer(msg.sender, amount);
}
```

`lastUpdateTimestamp` is 0 and the model block timestamp is 1, so `timeDelta` is 1 without `vm.warp`. The per-second rate is 60606060606060606.

## Root cause

The debt read inside `_validateBorrow` multiplies scaled debt by the stored index. That index is stale until `updateReserveState`. The check and the accrual are in the wrong order, so the borrower is allowed to add debt that the updated index cannot support.

## Preconditions

- The borrower already has 99 ether of scaled debt and the index is 1e18.
- `maxDebt` is 100 ether.
- At least one second has passed since `lastUpdateTimestamp`. The pool holds 10 rTKN of liquidity.

## Attack walkthrough

1. `getPositionDebt` returns 99 ether.
2. `_borrow(1 ether)` calls `_validateBorrow`. `100 ether < 99 ether + 1 ether` is false.
3. `updateReserveState` sets `usageIndex` to 1060606060606060606.
4. The new borrow is added on that index and 1 rTKN is transferred to the borrower.
5. `getPositionDebt` is greater than 100 ether.
6. The control calls `updateReserveState` first. The same 1 ether borrow reverts and the borrower receives 0.

## Diagrams

```mermaid
flowchart TD
    A["Stale debt reads 99 against a 100 cap"] --> B["Borrower requests 1 more rTKN"]
    B --> C["VULN: validate runs before accrual"]
    C --> D["Usage index moves to 1060606060606060606"]
    D --> E["1 rTKN is transferred"]
    E --> F["Position debt is above the 100 rTKN cap"]
```

## Fix

**Accrue interest before the borrow's collateral check.** `_borrow` now calls
`updateReserveState()` before `_validateBorrow()`, so the debt the check reads is priced on the
current `usageIndex`. Only the order of the two calls changes; storage layout and the external
interface are unchanged, and the PoC's own `_borrowFixed` control function is left as it was.

```diff
     function _borrow(uint256 amount) external {
-        // @> VULN: collateral is checked on the stale usage index, then interest accrues
-        _validateBorrow(amount);
+        // FIX: accrue interest first, then check collateral on the updated usage index
         updateReserveState();
+        _validateBorrow(amount);
         scaledDebt[msg.sender] += amount * 1e18 / usageIndex;
         borrowed = amount;
         asset.transfer(msg.sender, amount);
```

**Why it stops the exploit.** The attack needs the check to see the stale 99 ether of debt. With
the fix, the elapsed second is accrued first: `usageIndex` becomes 1060606060606060606 and the
same 99 ether of scaled debt is worth 104999999999999999994 wei. `100 ether < 104.99... ether + 1 ether`
is true, so `_borrow` reverts with `NotEnoughCollateralToBorrow`: the borrower receives 0 rTKN,
no scaled debt is added and the pool keeps its 10 rTKN. Borrowers with room under the cap still
borrow, now limited by their accrued debt.

**Provenance.** This is the recommendation of Pashov Audit Group's H-26 (update the reserve state
first, then validate). No fix commit could be checked: the Regnum Aurum contracts repository is
private and the 2025-05-06 report is no longer at its original URL; the finding text is kept by
[AuditVault #66188](https://github.com/Auditware/AuditVault/blob/main/findings/66188-h-26-stale-interest-accrual-allows-over-borrowing-pashov-aud.md).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66188-h-26-stale-interest-accrual-allows-over-borrowing-pashov-aud.sol](patch/src/test/66188-h-26-stale-interest-accrual-allows-over-borrowing-pashov-aud.sol);
[test/66188-h-26-stale-interest-accrual-allows-over-borrowing-pashov-aud_patch.sol](test/66188-h-26-stale-interest-accrual-allows-over-borrowing-pashov-aud_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_borrows_against_stale_debt` (control, original code) | PASS: 1 rTKN borrowed, position debt above the 100 rTKN cap |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `NotEnoughCollateralToBorrow`; accrued debt 104999999999999999994 wei, borrower gets 0, pool keeps 10 rTKN, scaled debt stays 99 ether |
| `test_patched_borrowWithinAccruedCapWorks` (functionality) | PASS: a borrower at 50 ether of scaled debt borrows 1 rTKN (debt 54030303030303030299 wei); borrowing exactly up to the cap works, 1 wei more reverts, and after another second a further borrow is refused |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops in `updateReserveState`, which now runs
before the collateral check.

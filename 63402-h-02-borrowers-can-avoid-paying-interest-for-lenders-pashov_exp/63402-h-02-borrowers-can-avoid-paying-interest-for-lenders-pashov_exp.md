# RegnumAurum: A dust borrow resets position.positionIndex to the current usageIndex while adding only pr

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63402-h-02-borrowers-can-avoid-paying-interest-for-lenders-pashov.md -->

## Root cause

A dust borrow resets position.positionIndex to the current usageIndex while adding only principal to rawDebtBalance, collapsing usageIndex/positionIndex to ~1 and wiping 50 crvUSD of accrued interest from the borrower's tracked debt, so lenders never receive it.

```solidity
        // Transfer borrowed amount to user
        IRToken(reserve.reserveRTokenAddress).transferAsset(msg.sender, amount);

        position.rawDebtBalance += underlyingAmount; // @> only the new principal is added; the accrued interest returned by mint is ignored while positionIndex is reset to usageIndex, collapsing usageIndex/positionIndex to ~1 and wiping all prior interest
    }

```

## Why it's exploitable here

A dust borrow resets position.positionIndex to the current usageIndex while adding only principal to rawDebtBalance, collapsing usageIndex/positionIndex to ~1 and wiping 50 crvUSD of accrued interest from the borrower's tracked debt, so lenders never receive it.

## Attack path

```mermaid
flowchart TD
  S0["Load borrower position"]
  S1["Add principal, drop accrued interest"]
  S2["Scaled-debt view entry"]
  S3["Delegate to internal calc"]
  S4["Zero index returns no debt"]
  H["A dust borrow resets position.positionIndex to the current usageIndex "]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L139** — Load borrower position: Loads the caller's borrow `position` — its `rawDebtBalance` and `positionIndex` — to update on this new borrow.
2. **L149** — Add principal, drop accrued interest: Root cause: borrow adds only principal to `rawDebtBalance` while the position's index is reset to `usageIndex`, wiping previously accrued interest.
3. **L152** — Scaled-debt view entry: Public view returning a user's current debt including interest, derived from the raw balance and the index ratio.
4. **L153** — Delegate to internal calc: Forwards to `_positionScaledDebt`, which applies the `usageIndex`/`positionIndex` ratio the exploit collapses to ~1.
5. **L158** — Zero index returns no debt: Returns zero for an uninitialized position (`positionIndex == 0`) before the interest-scaling formula runs.
6. **L159** — Interest via index ratio: Debt = principal x `usageIndex`/`positionIndex`; after the borrow resets `positionIndex` to `usageIndex`, this ratio is ~1 so interest vanishes.
7. **L172** — Wire reserve debt token: Setup: records the reserve's debt-token address during reserve initialization.

## Fix

**Add the accrued interest returned by mint to rawDebtBalance.** `borrow()` now keeps the third
return value of `DebtToken.mint`, `balanceIncrease` (the interest accrued on the existing debt),
and adds it to `rawDebtBalance` together with the new principal. Only those two lines of
`LendingPool.borrow()` change; storage layout and interface are unchanged.

```diff
     function borrow(uint256 amount, address adapter, bytes memory data) external {
         Position storage position = positions[msg.sender];
 
-        (, uint256 underlyingAmount, , ) = IDebtToken(reserve.reserveDebtTokenAddress).mint(msg.sender, msg.sender, amount, reserve.usageIndex, abi.encode(adapter, data));
+        (, uint256 underlyingAmount, uint256 balanceIncrease, ) = IDebtToken(reserve.reserveDebtTokenAddress).mint(msg.sender, msg.sender, amount, reserve.usageIndex, abi.encode(adapter, data));
 
         // We need to update the position index of the user
         position.positionIndex = reserve.usageIndex;
 
         // Transfer borrowed amount to user
         IRToken(reserve.reserveRTokenAddress).transferAsset(msg.sender, amount);
 
-        position.rawDebtBalance += underlyingAmount; // @> only the new principal is added; the accrued interest returned by mint is ignored while positionIndex is reset to usageIndex, collapsing usageIndex/positionIndex to ~1 and wiping all prior interest
+        position.rawDebtBalance += underlyingAmount + balanceIncrease; // FIX: the accrued interest returned by mint is added too, so resetting positionIndex to usageIndex keeps it in the debt
     }
```

**Why it stops the exploit.** The attack relies on the dust borrow resetting `positionIndex` to the
current `usageIndex`, which makes the `usageIndex / positionIndex` factor 1 and drops whatever
interest had accrued. With the fix, the interest that `mint` reports is moved into
`rawDebtBalance` at the same moment the index is reset, so nothing is lost: after borrowing
1000 crvUSD at index 1.0, letting the index reach 1.05 (debt 1050) and borrowing 20 crvUSD of
dust, the tracked debt is 1070 crvUSD instead of 1020, and it matches the debt token's own
balance. The exploit finds no erased interest and `run()` reverts with `no interest erased`.

**Provenance.** This is the Pashov Audit Group recommendation ("Add interest increase to
`rawDebtBalance` too") from the
[RegnumAurum security review](https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-08-12.md).
The finding is marked Resolved and the report lists fixes-review commit `824afcb` of
`RegnumAurumAcquisitionCorp/contracts`, but that repository is not public, so the shipped code
could not be checked; the patch implements the recommendation in place. It is the same change
the PoC's own `LendingPoolFixed` control already makes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63402-h-02-borrowers-can-avoid-paying-interest-for-lenders-pashov.sol](patch/src/test/63402-h-02-borrowers-can-avoid-paying-interest-for-lenders-pashov.sol);
[test/63402-h-02-borrowers-can-avoid-paying-interest-for-lenders-pashov_patch.sol](test/63402-h-02-borrowers-can-avoid-paying-interest-for-lenders-pashov_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_dustBorrowErasesAccruedInterest` (control, original code) | PASS: debt 1050 before the dust borrow, 1020 after it; 50 crvUSD of interest erased |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `no interest erased`; the same sequence leaves a debt of 1070 crvUSD, equal to the debt token's balance |
| `test_patched_borrowTracksPrincipalAndInterest` (functionality) | PASS: borrows are paid out, a borrow with no accrual adds only its principal, and interest from two accrual periods carries over (1091, then 1165.55 crvUSD) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops in the dust borrow, after `mint` has
returned the 50 crvUSD of interest that the patched line adds to `rawDebtBalance`.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63402-h-02-borrowers-can-avoid-paying-interest-for-lenders-pashov_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A dust borrow resets position.positionIndex to the current usageIndex while adding only principal to rawDebtBalance, collapsing usageIndex/p**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

# Folks Finance: Missing utilisation-ratio guard: on a fresh pool the attacker pushes totalDebt (1e18) far 

> **Vulnerability classes:** vuln/theft · vuln/locked-funds · vuln/unfair-mint
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61019-infinite-interest-rate-bug-immunefi-folks-finance-git.md -->

## Root cause

Missing utilisation-ratio guard: on a fresh pool the attacker pushes totalDebt (1e18) far above totalDeposits (1e5), so calcUtilisationRatio returns 1e31 (>>100%) and the variable borrow rate explodes to ~4e31; after one block the attacker's 1e5-wei deposit over-mints to a ~5.7e23 underlying claim (~5.7e18x the pool's real asset base), letting them drain the entire pool and steal every co-deposito

```solidity
    /// utilisation ratio runs far above 1e18 (100%), exploding every downstream
    /// interest rate.
    function calcUtilisationRatio(uint256 totalDebt, uint256 totalDeposits) internal pure returns (uint256) {
        return totalDeposits > 0 ? totalDebt.mulDiv(ONE_18_DP, totalDeposits) : 0; // @> no `if (totalDebt > totalDeposits) revert RatioExceedsOne();` guard: utilisation exceeds 1e18 when debt > deposits, exploding the borrow/deposit rates
    }

```

## Why it's exploitable here

Missing utilisation-ratio guard: on a fresh pool the attacker pushes totalDebt (1e18) far above totalDeposits (1e5), so calcUtilisationRatio returns 1e31 (>>100%) and the variable borrow rate explodes to ~4e31; after one block the attacker's 1e5-wei deposit over-mints to a ~5.7e23 underlying claim (~5.7e18x the pool's real asset base), letting them drain the entire pool and steal every co-depositor's funds (protocol insolvency + direct theft).

## Attack path

```mermaid
flowchart TD
  S0["Setup: full-precision mulDiv"]
  S1["Utilisation ratio has no cap"]
  S2["Stable borrow-rate calc"]
  S3["Deposit-rate calc"]
  S4["Setup: share balance storage"]
  H["Missing utilisation-ratio guard: on a fresh pool the attacker pushes t"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L72** — Setup: full-precision mulDiv: Setup: assembly in `mulDiv` computes the 512-bit intermediate — precise math that faithfully returns the runaway ratio, not the bug.
2. **L135** — Utilisation ratio has no cap: Root cause: `totalDebt.mulDiv(ONE_18_DP, totalDeposits)` is returned uncapped, so debt 1e18 over deposits 1e5 gives a 1e31 ratio (>>100%).
3. **L167** — Stable borrow-rate calc: `calcStableBorrowInterestRate` consumes the uncapped ratio, turning out-of-range utilisation into an absurd rate.
4. **L212** — Deposit-rate calc: `calcDepositInterestRate` also scales off the runaway utilisation, inflating per-block yield on the attacker's tiny deposit.
5. **L304** — Setup: share balance storage: Setup: `balanceOf` tracks pool shares — the ledger the attacker's over-minted claim gets written into.
6. **L405** — Abstract utilisation-ratio hook: `_utilisationRatio` is the virtual hook implemented by the uncapped formula above.
7. **L440** — Call site feeds interest accrual: Here the uncapped `utilisationRatio` enters accrual, exploding the borrow rate to ~4e31 and over-minting the attacker's claim after one block.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 61019-infinite-interest-rate-bug-immunefi-folks-finance-git_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Missing utilisation-ratio guard: on a fresh pool the attacker pushes totalDebt (1e18) far above totalDeposits (1e5), so calcUtilisationRatio**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Revert when total debt exceeds total deposits in calcUtilisationRatio.** `MathUtils.calcUtilisationRatio`
now reverts with `RatioExceedsOne` when `totalDebt > totalDeposits`, so utilisation can never pass
100% (1e18). This is the fix Folks Finance shipped
([commit 91ab9a3, "add extra checks to math lib (#225)"](https://github.com/Folks-Finance/xchain-contracts/commit/91ab9a3c9a2aa465053459719d20146947c3772f)).
Nothing else changes: the rate formulas, the pool's storage layout and its interface are untouched,
and `RatioExceedsOne` was already declared in the PoC's `MathUtils`.

```diff
-    /// @dev VULNERABLE: pre-fix calcUtilisationRatio (audited commit 91ab9a3~1).
-    /// Missing the `if (totalDebt > totalDeposits) revert RatioExceedsOne();`
-    /// guard that PR #225 added — so when totalDebt exceeds totalDeposits the
-    /// utilisation ratio runs far above 1e18 (100%), exploding every downstream
-    /// interest rate.
+    /// @dev PATCHED: calcUtilisationRatio as fixed by PR #225 (commit 91ab9a3).
+    /// Debt above deposits now reverts with RatioExceedsOne, so utilisation can
+    /// never exceed 1e18 (100%) and the downstream interest rates stay bounded.
+    /// FIX: the guard line below is the only code change.
     function calcUtilisationRatio(uint256 totalDebt, uint256 totalDeposits) internal pure returns (uint256) {
-        return totalDeposits > 0 ? totalDebt.mulDiv(ONE_18_DP, totalDeposits) : 0; // @> no `if (totalDebt > totalDeposits) revert RatioExceedsOne();` guard: utilisation exceeds 1e18 when debt > deposits, exploding the borrow/deposit rates
+        if (totalDebt > totalDeposits) revert RatioExceedsOne(); // FIX: utilisation can never exceed 100%
+        return totalDeposits > 0 ? totalDebt.mulDiv(ONE_18_DP, totalDeposits) : 0;
     }
```

**Why it stops the exploit.** The attack needs `updateInterestRates` to price 1e18 of debt against
only 1e5 of deposits, a utilisation of 1e31 that drives the variable borrow rate above 1e31. With
the guard, that recompute inside `updateWithBorrow(1e18)` reverts with `RatioExceedsOne()`: the
borrow is never booked, no rate is computed, no index accrues and nothing is withdrawn. Run step by
step against the patched pool, the rate stays at its base 1.75%/yr (`17500000000000000`), the
attacker's receipt redeems for exactly its own 50,000 wei, and the honest co-depositor withdraws
its full 50,000.

**Provenance.** Folks Finance's fix commit adds the same `RatioExceedsOne` guard to
`calcUtilisationRatio`, `calcStableBorrowRatio` and `calcStableDebtToTotalDebtRatio`, and routes the
borrow/withdraw liquidity checks through `calcAvailableLiquidity`. The patch adopts only the
`calcUtilisationRatio` guard, the part that removes this bug (the PoC uses no stable debt); the
guard line is verbatim. The doc comment above the function is rewritten so it no longer calls the
code vulnerable, keeping the line numbers stable. The PoC's existing `HubPoolFixed` control is left
unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61019-infinite-interest-rate-bug-immunefi-folks-finance-git.sol](patch/src/test/61019-infinite-interest-rate-bug-immunefi-folks-finance-git.sol);
[test/61019-infinite-interest-rate-bug-immunefi-folks-finance-git_patch.sol](test/61019-infinite-interest-rate-bug-immunefi-folks-finance-git_patch.sol)
runs the same `Exploit` against it.

```bash
cd 61019-infinite-interest-rate-bug-immunefi-folks-finance-git_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_infiniteInterestRate_drainsPool` (control, original code) | PASS: variable rate > 1e31, attacker claim > 1e23 against a 1e5 asset base, the honest 50,000 stolen to the attacker EOA, pool left empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `RatioExceedsOne()`; no rate recorded, no over-minted claim, nothing stolen |
| `test_patched_honestDepositorKeepsFunds` (attack steps one by one) | PASS: the 1e18 borrow reverts, rate stays 1.75%/yr, attacker gets back only its 50,000, the honest depositor recovers its 50,000 |
| `test_patched_legitimateBorrowAndAccrualStillWork` (functionality) | PASS: a 20% utilisation borrow works, rate 3.08%/yr, deposit index 1.00555 after a year, half the receipt redeems 0.5028e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the new guard in `calcUtilisationRatio`,
where the 1e18 borrow reverts.

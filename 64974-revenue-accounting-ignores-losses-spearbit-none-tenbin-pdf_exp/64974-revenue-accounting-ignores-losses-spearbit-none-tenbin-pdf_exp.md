# Tenbin: Revenue accounting never subtracts vault losses

> **Vulnerability classes:** vuln/theft · vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64974-revenue-accounting-ignores-losses-spearbit-none-tenbin-pdf.md -->

## Root cause

Revenue accounting never subtracts vault losses, so after a 100->120->105 gain-then-loss the stale pendingRevenue (20) exceeds true net yield (5); withdrawRevenue(20) pays out the full stale figure, draining 15 units of manager principal collateral to the collector (sink) as fake revenue.

```solidity

    function _realizeRevenue(address collateral, IERC4626 vault) internal {
        uint256 newRevenue = _computeNewRevenue(collateral, vault);
        if (newRevenue > 0) pendingRevenue[collateral] += newRevenue; // @> only positive deltas booked; a totalAssets loss is never subtracted from pendingRevenue
    }

```

## Why it's exploitable here

Revenue accounting never subtracts vault losses, so after a 100->120->105 gain-then-loss the stale pendingRevenue (20) exceeds true net yield (5); withdrawRevenue(20) pays out the full stale figure, draining 15 units of manager principal collateral to the collector (sink) as fake revenue.

## Attack path

```mermaid
flowchart TD
  S0["Token decimals constant"]
  S1["Reentrancy error declaration"]
  S2["Register collateral vault"]
  S3["Store collateral-vault mapping"]
  S4["Compute revenue since checkpoint"]
  H["Revenue accounting never subtracts vault losses, so after a 100->120->"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L46** — Token decimals constant: Setup: declares the token's 18 decimals.
2. **L111** — Reentrancy error declaration: Setup: custom error used by the contract's reentrancy guard.
3. **L140** — Register collateral vault: Setup: links a collateral token to its yield-bearing ERC4626 vault.
4. **L141** — Store collateral-vault mapping: Setup: records the vault used to measure that collateral's yield.
5. **L157** — Compute revenue since checkpoint: Measures yield gained since the last checkpoint — a positive-only figure that ignores any drop in the vault's value.
6. **L158** — Add gains, never subtract losses: Only ever ADDS positive revenue and never subtracts vault losses, so `pendingRevenue` ratchets up and stays stale above true net yield.
7. **L169** — Withdraw guard uses stale total: The only withdraw check compares against the inflated `pendingRevenue`, so a withdrawal of fake revenue passes and drains manager principal.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 64974-revenue-accounting-ignores-losses-spearbit-none-tenbin-pdf_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **Revenue accounting never subtracts vault losses, so after a 100->120->105 gain-then-loss the stale pendingRevenue (20) exceeds true net yiel**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Subtract vault losses from pending revenue before any revenue withdrawal.** Revenue is now
computed by `_getRevenue`, the function Tenbin shipped: a rise in the vault's `totalAssets` above
the checkpoint is added to `pendingRevenue`, and a drop below it is subtracted (or zeroes it).
`_realizeRevenue` stores that result. `withdrawRevenue`, the storage layout and the external
interface are unchanged. This is the fix Tenbin shipped in commit `d04a30df`
([`_getRevenue` in CollateralManager.sol](https://github.com/tenbinlabs/tenbin-contracts/blob/d04a30df7e3cc7e3fbed6a125435eab87f53493b/src/CollateralManager.sol#L431-L448)).

```diff
-    // --- Verbatim vulnerable revenue calculation ---
-    function _computeNewRevenue(address collateral, IERC4626 vault) internal view returns (uint256 revenue) {
+    // --- FIX: Tenbin's shipped _getRevenue - revenue is net of vault losses ---
+    /// @dev If a loss is incurred, it will be subtracted from the revenue or zeroed out
+    function _getRevenue(address collateral, IERC4626 vault) internal view returns (uint256 revenue) {
+        uint256 previousRevenue = pendingRevenue[collateral];
         uint256 totalAssets = vault.totalAssets();
         uint256 lastTotal = lastTotalAssets[collateral];
         if (totalAssets > lastTotal) {
-            unchecked {
-                revenue = totalAssets - lastTotal;
-            }
+            uint256 gain = totalAssets - lastTotal;
+            revenue = previousRevenue + gain;
+        } else if (totalAssets < lastTotal) {
+            uint256 loss = lastTotal - totalAssets;
+            revenue = loss >= previousRevenue ? 0 : previousRevenue - loss;
+        } else {
+            revenue = previousRevenue;
         }
     }
 
     function _realizeRevenue(address collateral, IERC4626 vault) internal {
-        uint256 newRevenue = _computeNewRevenue(collateral, vault);
-        if (newRevenue > 0) pendingRevenue[collateral] += newRevenue; // @> only positive deltas booked; a totalAssets loss is never subtracted from pendingRevenue
+        pendingRevenue[collateral] = _getRevenue(collateral, vault); // FIX: a totalAssets loss now reduces pendingRevenue
     }
```

**Why it stops the exploit.** The attack relies on `pendingRevenue` staying at 20 after the vault
falls from 120 to 105. With the fix, the `withdrawRevenue(20)` call first realizes the 15 loss:
`pendingRevenue` becomes 20 - 15 = 5, so `amount > totalRevenue` holds and the call reverts with
`ExceedsPendingRevenue` before any transfer. The manager keeps all 1000 of its principal, the
collector receives nothing, and no LOST-collateral is marked at the sink. The 5 of real net yield
can still be withdrawn.

**Provenance.** Spearbit's recommendation was to fold loss handling into `_realizeRevenue`. Tenbin
replied "Fixed in commit d04a30df", and Spearbit verified that the commit "updates `_getRevenue` to
subtract losses from `pendingRevenue`". The patch copies that `_getRevenue` verbatim, except that
`_totalAssets(vault)` is written as `vault.totalAssets()`: this reduction models the vault's assets
directly. In Tenbin's code, every caller stores the result of `_getRevenue`; here `_realizeRevenue`
does. The internal `_computeNewRevenue` is replaced, which moves the later lines of the file down by 5.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64974-revenue-accounting-ignores-losses-spearbit-none-tenbin-pdf.sol](patch/src/test/64974-revenue-accounting-ignores-losses-spearbit-none-tenbin-pdf.sol);
[test/64974-revenue-accounting-ignores-losses-spearbit-none-tenbin-pdf_patch.sol](test/64974-revenue-accounting-ignores-losses-spearbit-none-tenbin-pdf_patch.sol)
runs the same `Exploit` against it.

```bash
cd 64974-revenue-accounting-ignores-losses-spearbit-none-tenbin-pdf_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_lossesIgnored_drainsPrincipalAsFakeRevenue` (control, original code) | PASS: the collector withdraws 20 after the 120 -> 105 loss; manager 1000 -> 980, 15 of principal drained |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ExceedsPendingRevenue`; manager keeps 1000, collector gets 0, no LOST marker |
| `test_patched_netYieldStillWithdrawable` (functionality) | PASS: after 100 -> 120 -> 105, `pendingRevenue` is 5; withdrawing 5 leaves 995 of principal |
| `test_patched_gainsBookedAndLossZeroesRevenue` (functionality) | PASS: a 20 gain is withdrawable in full; a 30 loss against 10 of revenue zeroes it |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the second revenue update, where
the 15 loss is subtracted and only 5 remains as revenue.

# Tenbin: A third-party direct deposit into the underlying ERC4626 vault is mislabeled as protocol r

> **Vulnerability classes:** vuln/theft · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64975-direct-vault-deposits-incorrectly-counted-as-revenue-leading.md -->

## Root cause

A third-party direct deposit into the underlying ERC4626 vault is mislabeled as protocol revenue by _computeNewRevenue; the collector withdraws it, draining 1000 collateral of the manager's own principal to the collector sink while true protocol yield is 0.

```solidity
    }

    // ── VERBATIM vulnerable code ────────────────────────────────────────────
    function _computeNewRevenue(address collateral, IERC4626 vault) internal view returns (uint256 revenue) {
        uint256 totalAssets = vault.totalAssets(); // @> counts third-party deposits as protocol revenue (uses raw vault totalAssets, not protocol-owned share value)
        uint256 lastTotal = lastTotalAssets[collateral];
```

## Why it's exploitable here

A third-party direct deposit into the underlying ERC4626 vault is mislabeled as protocol revenue by _computeNewRevenue; the collector withdraws it, draining 1000 collateral of the manager's own principal to the collector sink while true protocol yield is 0.

## Attack path

```mermaid
flowchart TD
  S0["Setup: token symbol field"]
  S1["Setup: token balance ledger"]
  S2["Setup: enter reentrancy guard"]
  S3["Setup: grant collector role"]
  S4["Revenue read from raw vault balance"]
  H["A third-party direct deposit into the underlying ERC4626 vault is misl"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L53** — Setup: token symbol field: Setup: declares the mock collateral token's `symbol`; harness scaffolding with no role in the exploit.
2. **L56** — Setup: token balance ledger: Setup: the mock ERC20's `balanceOf` mapping, used to fund the manager and vault before the drain.
3. **L147** — Setup: enter reentrancy guard: Setup: sets the reentrancy-guard slot to the entered state; wiring on the withdraw path, not the bug.
4. **L184** — Setup: grant collector role: Setup: grants `COLLECTOR_ROLE` to the account that will later pull the mislabeled revenue out as real funds.
5. **L200** — Revenue read from raw vault balance: Root-cause bug: `_computeNewRevenue` treats the underlying vault's asset balance as profit, so a stranger's direct deposit is booked as protocol revenue.
6. **L215** — Collector withdraws phantom revenue: `withdrawRevenue`, gated only by `COLLECTOR_ROLE`, lets the collector pull the falsely-counted revenue out as the manager's own principal.
7. **L222** — Cap check against inflated total: The only guard checks `amount` against `totalRevenue`, which the direct deposit already inflated, so the 1000-collateral drain passes.

## Fix

**Measure revenue as the value of the vault shares the manager owns.** `_computeNewRevenue` now
values `vault.balanceOf(address(this))` shares with `previewRedeem` instead of reading the vault's
raw `totalAssets()`, and the two `lastTotalAssets` baseline writes use the same measure, so revenue
and baseline are compared like for like. No state variable, function signature or other logic changes.
This is the measure Tenbin shipped for this finding: Spearbit records it as fixed in commit
d04a30df, where `CollateralManager` computes revenue and every baseline with
[`_totalAssets(vault) = vault.convertToAssets(vault.balanceOf(address(this)))`](https://github.com/tenbinlabs/tenbin-contracts/blob/d04a30df7e3cc7e3fbed6a125435eab87f53493b/src/CollateralManager.sol#L427-L448).

```diff
         IERC4626 vault = vaults[collateral];
         IERC20(collateral).approve(address(vault), amount);
         vault.deposit(amount, address(this));
-        lastTotalAssets[collateral] = vault.totalAssets();
+        lastTotalAssets[collateral] = vault.previewRedeem(vault.balanceOf(address(this))); // FIX: baseline = protocol-owned share value
     }
 
     // ── VERBATIM vulnerable code ────────────────────────────────────────────
     function _computeNewRevenue(address collateral, IERC4626 vault) internal view returns (uint256 revenue) {
-        uint256 totalAssets = vault.totalAssets(); // @> counts third-party deposits as protocol revenue (uses raw vault totalAssets, not protocol-owned share value)
+        uint256 totalAssets = vault.previewRedeem(vault.balanceOf(address(this))); // FIX: value only the shares this contract owns
         uint256 lastTotal = lastTotalAssets[collateral];
```

```diff
-        lastTotalAssets[collateral] = vault.totalAssets();
+        lastTotalAssets[collateral] = vault.previewRedeem(vault.balanceOf(address(this))); // FIX: same measure as the revenue check
         emit RevenueWithdraw(collateral, amount);
```

**Why it stops the exploit.** The attack relies on a stranger's deposit raising the vault's
`totalAssets()` from 1000 to 2000, which the old code booked as 1000 of revenue. That deposit mints
1000 new shares to the third party, so the manager's 1000 shares are still worth
1000 × 2000 / 2000 = 1000, the same as the baseline. New revenue is 0, `pendingRevenue` stays 0, and
the collector's `withdrawRevenue(collateral, 1000)` reverts with `ExceedsPendingRevenue`. The
manager keeps its 1000 collateral reserve and the sink receives nothing. Real yield still counts:
when the vault earns, the manager's shares gain value and that gain is withdrawable.

**Provenance.** Spearbit's recommendation (`previewRedeem(balanceOf(this))`) and Tenbin's shipped
code (`convertToAssets(balanceOf(this))`) use the same measure; they are equal for a vault without
withdrawal fees. The PoC's vault double implements `previewRedeem` but not `convertToAssets`, so the
patch uses `previewRedeem`. Spearbit's sample changed only `_computeNewRevenue`; the patch also
changes the two baseline writes, as Tenbin's code does, so that revenue is not measured against a
`totalAssets()` baseline. Tenbin's public repository starts after the fix (its first commit already
uses `_totalAssets`), so there is no published diff to copy; the patch applies that measure to the
PoC's verbatim code.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64975-direct-vault-deposits-incorrectly-counted-as-revenue-leading.sol](patch/src/test/64975-direct-vault-deposits-incorrectly-counted-as-revenue-leading.sol);
[test/64975-direct-vault-deposits-incorrectly-counted-as-revenue-leading_patch.sol](test/64975-direct-vault-deposits-incorrectly-counted-as-revenue-leading_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_directDepositDrainsPrincipal` (control, original code) | PASS: 1000 of the manager's reserve drained to the sink; true protocol yield 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `ExceedsPendingRevenue`; manager reserve 1000, sink 0, pending revenue 0, manager still owns 1000 shares |
| `test_patched_thirdPartyDepositIsNotRevenue` | PASS: after a 1000 third-party deposit (vault `totalAssets()` 2000) even a 1-wei revenue withdrawal reverts; the third party keeps its 1000 shares |
| `test_patched_realYieldStillWithdrawable` | PASS: 200 of yield on a vault half owned by the manager makes its shares worth 1100; the collector withdraws exactly 100, the baseline becomes 1100, and a further 1 wei reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the revenue read in
`_computeNewRevenue`, which now values only the manager's own shares.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 64975-direct-vault-deposits-incorrectly-counted-as-revenue-leading_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **A third-party direct deposit into the underlying ERC4626 vault is mislabeled as protocol revenue by _computeNewRevenue; the collector withdr**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

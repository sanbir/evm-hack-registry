<!-- source-auditvault: 18210-lack-of-return-value-checks-can-lead-to-unexpected-results-t.md -->
# Origin Dollar (OUSD): `CompoundStrategy.liquidate()` ignores Compound's redeem error code

Trail of Bits finding **TOB-OUSD-019** ("Lack of return value checks can lead to
unexpected results"). This PoC deploys the **real audited Origin Dollar source**
and drives the real exploit path end-to-end in an empty local genesis.

## Root cause

`CompoundStrategy.liquidate()` redeems the strategy's entire cToken balance back to
the underlying asset, but **discards the return value** of `cToken.redeem`:

```solidity
// src/strategies/CompoundStrategy.sol  (audited commit 06ed1650, liquidate L73-L87)
function liquidate() external onlyVaultOrGovernor {
    for (uint256 i = 0; i < assetsMapped.length; i++) {
        ICERC20 cToken = _getCTokenFor(assetsMapped[i]);
        if (cToken.balanceOf(address(this)) > 0) {
            cToken.redeem(cToken.balanceOf(address(this)));   // <-- return value IGNORED (L78)
            IERC20 asset = IERC20(assetsMapped[i]);
            asset.safeTransfer(vaultAddress, asset.balanceOf(address(this)));
        }
    }
}
```

Compound's `cToken.redeem` is documented to return `0` on success and a **non-zero
error code otherwise** (see `ICompound.ICERC20.redeem`), and it **does not revert**
when a redemption fails (e.g. `TOKEN_INSUFFICIENT_CASH = 9` when a highly-utilised
market has no cash to pay out). Because the strategy never checks the code, a
**failed redemption is silently treated as success**: `liquidate()` runs to
completion without reverting while `0` underlying is actually withdrawn, then
transfers the strategy's (unchanged, `0`) underlying balance to the Vault. The
funds stay stranded in Compound while the caller is told the strategy was emptied.

## The exploit (real numbers)

1. The strategy invests **100 USDC** into Compound → it holds **5,000 cUSDC**
   (`100e6 * 1e18 / 2e14`), Compound holds 100 USDC of cash.
2. The Compound market becomes illiquid — a borrower draws out all 100 USDC of cash
   (a normal, common state for a 100%-utilised money market).
3. The Governor calls `liquidate()` to pull all funds back to the Vault.
4. `cToken.redeem(5000e8)` finds insufficient cash and returns error code **9**,
   **without reverting** and **without transferring** anything.
5. The strategy ignores the code and reports success.

**Harm asserted (with numbers):**

| Quantity | Value |
|---|---|
| `cToken.redeem` return code | **9** (INSUFFICIENT_CASH) — a failure, ignored |
| `liquidate()` outcome | **succeeds / does not revert** |
| USDC delivered to the Vault | **0** (of the expected 100) |
| cUSDC left stranded in the strategy | **5,000 cUSDC = 100 USDC** |
| `strategy.checkBalance(USDC)` after "liquidation" | **100e6** (funds still there) |

A fixed `liquidate()` (`require(cToken.redeem(...) == 0, "Redeem failed")`, shipped
in commit `ed83f5d6`) would instead **revert** and surface the failure, preventing
the protocol from treating the illiquid strategy as emptied.

## Sequence

```mermaid
sequenceDiagram
    participant Gov as Governor / Vault
    participant Strat as CompoundStrategy (real audited)
    participant CToken as Compound cUSDC (illiquid)
    Note over Strat,CToken: strategy holds 5,000 cUSDC (=100 USDC)#59; market cash = 0
    Gov->>Strat: liquidate()
    Strat->>CToken: redeem(5,000 cUSDC)
    CToken-->>Strat: return 9 (INSUFFICIENT_CASH)<br/>no revert, no transfer
    Note over Strat: return value IGNORED (L78)
    Strat->>Strat: safeTransfer(vault, balanceOf=0)
    Strat-->>Gov: returns OK (no revert)
    Note over Gov,CToken: 100 USDC stranded in Compound#59;<br/>protocol believes strategy is liquidated
```

## Fix

**Require Compound's redeem to return 0 in CompoundStrategy.liquidate().** `liquidate()` now wraps
`cToken.redeem(...)` in `require(... == 0, "Redeem failed")`, the same check `withdraw()` already
applies to `redeemUnderlying`. Nothing else changes (storage layout, interface, `deposit()`,
`withdraw()`). This is the change Origin shipped for this finding in commit
[`ed83f5d6`](https://github.com/OriginProtocol/origin-dollar/commit/ed83f5d637cfb3cbd17f6faa250c2339e0fc0c7b)
("[TOB-OUSD-019] Check return values of external contract calls", PR #387).

```diff
             // Redeem entire balance of cToken
             ICERC20 cToken = _getCTokenFor(assetsMapped[i]);
             if (cToken.balanceOf(address(this)) > 0) {
-                cToken.redeem(cToken.balanceOf(address(this)));
+                require(
+                    cToken.redeem(cToken.balanceOf(address(this))) == 0,
+                    "Redeem failed"
+                );
                 // Transfer entire balance to Vault
                 IERC20 asset = IERC20(assetsMapped[i]);
                 asset.safeTransfer(
```

**Why it stops the exploit.** The key step is `cToken.redeem(5000 cUSDC)` in a market with no cash:
Compound returns error code 9 without reverting or transferring anything, and the vulnerable
`liquidate()` carried on and returned normally with 0 USDC sent to the Vault. The patched
`liquidate()` checks the code and reverts with `Redeem failed`, so the caller learns that the
100 USDC were not moved and the strategy is not treated as emptied. In the Playground run,
`Exploit.run()` reverts at that line and is rolled back: the strategy still holds 5,000 cUSDC,
`checkBalance(USDC)` is still 100e6 and the Vault holds 0. The test then shows the failure is
recoverable: after a borrower returns 100 USDC of cash to the market, the same `liquidate()`
delivers all 100 USDC to the Vault.

**Provenance.** Trail of Bits recommended checking the return value of every call listed in
TOB-OUSD-019. Origin's fix commit covers all of them (Governor, `IStrategy` return types, the Aave
and ThreePool strategies); only its `CompoundStrategy.liquidate()` hunk is on this PoC's path, and
it is applied verbatim to the Playground's single-file copy of the audited `CompoundStrategy`. The
one line becomes four, so later lines move down by three. The registry PoC test runs the vendored
contracts in [`src/`](src/), which stay unmodified.

**Verified with Foundry.** The patched Playground file and its test live next to the synthetic file
in the crypto.training repository:
`scripts/poc-configs/synthetic/patched/18210-lack-of-return-value-checks-can-lead-to-unexpected-results-t/18210-lack-of-return-value-checks-can-lead-to-unexpected-results-t.sol` and
`scripts/poc-configs/synthetic/patched/18210-lack-of-return-value-checks-can-lead-to-unexpected-results-t/18210-lack-of-return-value-checks-can-lead-to-unexpected-results-t_patch.sol`.
The diff above is the whole change ([`patch/fix.diff`](patch/fix.diff)). From the crypto.training
repository root (it stages both files into `test/`, runs this folder's suite and removes them again):

```bash
node scripts/run-site-patch-test.mjs 18210-lack-of-return-value-checks-can-lead-to-unexpected-results-t -vv
```

| Test | Result |
|---|---|
| `test_liquidateIgnoresFailedCompoundRedeem` (control, original code) | PASS: redeem returns 9, `liquidate()` does not revert, the Vault receives 0 USDC, 5,000 cUSDC (100 USDC) stay in the strategy |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Redeem failed`; 5,000 cUSDC and `checkBalance` 100e6 unchanged, Vault 0; after 100 USDC of cash returns to the market, `liquidate()` sends 100e6 USDC to the Vault |
| `test_patched_liquidateSendsEverythingToVault` (functionality) | PASS: in a liquid market `liquidate()` redeems all 5,000 cUSDC and the Vault receives 100e6 USDC |
| `test_patched_withdrawThenLiquidate` (functionality) | PASS: `withdraw()` of 40 USDC to a user, then `liquidate()` sends the remaining 60 USDC to the Vault |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed strategy. "Go to the fix" stops on the `require` that now rejects
Compound's error code 9.

## Reproduce

```bash
_shared/run-poc/run_poc.sh 18210-lack-of-return-value-checks-can-lead-to-unexpected-results-t_exp -vvvvv
```

The real audited contracts deployed by the test:
`src/strategies/CompoundStrategy.sol`, `src/utils/InitializableAbstractStrategy.sol`,
`src/governance/Governable.sol`, `src/strategies/ICompound.sol` — copied verbatim
from Origin Dollar commit
[`06ed1650`](https://github.com/OriginProtocol/origin-dollar/blob/06ed1650124d675490c79a9ef0d4dce53e982ff2/contracts/contracts/strategies/CompoundStrategy.sol)
(the ToB-audited version; the fix is
[`ed83f5d6`](https://github.com/OriginProtocol/origin-dollar/commit/ed83f5d637cfb3cbd17f6faa250c2339e0fc0c7b)).
Only the external Compound cToken (faithful error-code semantics) and the opaque
USDC ERC20 are minimal stand-ins.

Sources: [Origin Dollar review (Trail of Bits)](https://github.com/trailofbits/publications/blob/master/reviews/OriginDollar.pdf), [AuditVault finding #18210](https://github.com/Auditware/AuditVault/blob/main/findings/18210-lack-of-return-value-checks-can-lead-to-unexpected-results-t.md).

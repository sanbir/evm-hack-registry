# Mellow Flexible Vaults — native token withdrawals permanently bricked

> **Vulnerability classes:** vuln/dos/frozen-funds · locked-funds · known-pattern

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/62108-h-3-unable-to-withdraw-native-tokens-because-vault-and-redee_exp.sol](test/62108-h-3-unable-to-withdraw-native-tokens-because-vault-and-redee_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62108-h-3-unable-to-withdraw-native-tokens-because-vault-and-redee.md -->
<!-- date: 2025-07 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `sector/token` · `platform/sherlock` · `locked-funds` · `reentrancy-guard`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — native-asset withdraw path always reverts; deposits stuck |
| **Protocol** | Mellow Flexible Vaults ShareModule / BasicRedeemHook |
| **Vulnerable code** | `getLiquidAssets` uses `IERC20(asset).balanceOf` for all assets |
| **Bug class** | Missing native-token branch |
| **Finding** | Sherlock 2025-07-mellow-flexible-vaults · #62108 · **H-3** |
| **Report** | [sherlock-audit/2025-07-mellow-flexible-vaults-judging](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62108-h-3-unable-to-withdraw-native-tokens-because-vault-and-redee.md) |
| **Status** | Fixed by protocol (PR #10). Reproduced as standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Protocol lists native token (`0xEeee…eEEeE`) as a supported asset.
2. Liquid-asset queries always call ERC20 `balanceOf` on the asset address.
3. Native sentinel has no code → call reverts → redeem processing is impossible.

---

## The vulnerable code

```solidity
function getLiquidAssets() public view returns (uint256) {
    return hook == address(0)
        ? IERC20(asset).balanceOf(address(this)) // @> VULN
        : IRedeemHook(hook).getLiquidAssets(asset);
    // FIX: if (asset == NATIVE) return address(this).balance;
}
```

---

## Root cause

Native ETH is not an ERC20. Using `balanceOf` on the sentinel address reverts, so both the no-hook path and `BasicRedeemHook` break for native vaults.

## Attack walkthrough / harm demo

1. Configure vault asset = native sentinel; deposit ETH.
2. Redeem queue calls `vault.getLiquidAssets()` → revert.
3. `processWithdraw` cannot complete; funds cannot leave via the redeem path.

## Diagrams

```mermaid
flowchart TD
    A["RedeemQueue needs liquid assets"] --> B["Vault.getLiquidAssets"]
    B --> C{"asset == NATIVE?"}
    C -->|"no branch exists"| D["IERC20.balanceOf on 0xEeee"]
    D --> E["REVERT — withdraw bricked"]
    C -->|"FIX"| F["return address this balance"]
```

## Impact

Any vault using native ETH as the asset cannot process redemptions. Deposited native value is stuck from the protocol's withdraw path (admin rescue aside).

## Sources

- [AuditVault finding #62108](https://github.com/Auditware/AuditVault/blob/main/findings/62108-h-3-unable-to-withdraw-native-tokens-because-vault-and-redee.md)
- [Sherlock issue #147](https://github.com/sherlock-audit/2025-07-mellow-flexible-vaults-judging/issues/147)
- Reduced source: `ShareModule.sol` / `BasicRedeemHook.sol` @ `eca8836`

## Fix

**Return the vault ETH balance when the asset is the native sentinel.** `Vault.getLiquidAssets` and `BasicRedeemHook.getLiquidAssets` now return the account's ETH balance when `asset` is `0xEeee…eEEeE`. ERC-20 assets still use `balanceOf`. Storage layout and the external interface are unchanged. This is the fix Mellow shipped ([PR #10](https://github.com/mellow-finance/flexible-vaults/pull/10)): `TransferLibrary.balanceOf` returns `account.balance` for ETH and `IERC20.balanceOf` otherwise.

```diff
     function getLiquidAssets() public view returns (uint256) {
         address hook_ = hook;
-        // native sentinel has no ERC20 code — balanceOf call reverts
-        return hook_ == address(0) ? IERC20View(asset).balanceOf(address(this)) : IRedeemHook(hook_).getLiquidAssets(asset); // @> VULN: balanceOf on native sentinel
-        // FIX: if (asset == NATIVE) return address(this).balance;
+        // FIX: native sentinel has no ERC20 code; use the vault ETH balance
+        return hook_ == address(0) ? (asset == NATIVE ? address(this).balance : IERC20View(asset).balanceOf(address(this))) : IRedeemHook(hook_).getLiquidAssets(asset);
+        // protocol: TransferLibrary.balanceOf returns account.balance for ETH
     }
```

```diff
     function getLiquidAssets(address asset) public view virtual returns (uint256 assets) {
         // msg.sender is the vault when called from Vault.getLiquidAssets
-        // @> VULN: balanceOf on native sentinel reverts
-        assets = IERC20View(asset).balanceOf(msg.sender);
-        // FIX: if (asset == NATIVE) return msg.sender.balance;
+        // FIX: native sentinel uses the vault ETH balance
+        assets = asset == NATIVE ? msg.sender.balance : IERC20View(asset).balanceOf(msg.sender);
+        // protocol: TransferLibrary.balanceOf returns account.balance for ETH
     }
```

**Why it stops the exploit.** The redeem path calls `vault.getLiquidAssets()` after 1 ETH is deposited. On the original code that call hits `IERC20.balanceOf` on the native sentinel, which has no code, so the query and `processWithdraw` both revert and the 1 ETH stays in the vault. With the fix the same query returns the vault's ETH balance. The PoC's `require(getLiquidAssetsReverted, "getLiquidAssets must revert for native")` then fails, `run()` reverts, and the deposit is rolled back. A later native query on that vault succeeds, and `processWithdraw` can pay the deposited ETH.

**Provenance.** Sherlock recorded the protocol fix as [PR #10](https://github.com/mellow-finance/flexible-vaults/pull/10). The first commits added the native branch in place: [ShareModule 9f10630](https://github.com/mellow-finance/flexible-vaults/commit/9f10630693eef4fc0c7cb8ebc1560726bd5a7416) returns `address(this).balance` when `asset == TransferLibrary.ETH`, and [BasicRedeemHook 1ab63c56](https://github.com/mellow-finance/flexible-vaults/commit/1ab63c56f1edf62570d38cb2d0768a27a39cf24d) does the same for vault and subvault balances. PR #10 then moved that branch into `TransferLibrary.balanceOf`. This reduced PoC has no `TransferLibrary`, so the patch applies the same native-vs-ERC20 branch at the two `getLiquidAssets` call sites. The finding also flags `BasicRedeemHook.callHook`; that function is not in this reduction.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/62108-h-3-unable-to-withdraw-native-tokens-because-vault-and-redee.sol](patch/src/test/62108-h-3-unable-to-withdraw-native-tokens-because-vault-and-redee.sol); [test/62108-h-3-unable-to-withdraw-native-tokens-because-vault-and-redee_patch.sol](test/62108-h-3-unable-to-withdraw-native-tokens-because-vault-and-redee_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `getLiquidAssets` reverts, `processWithdraw` reverts, 1 ETH stuck |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `getLiquidAssets must revert for native`; exploit keeps 1 ETH, vault holds 0; native query then returns the vault ETH balance |
| `test_patched_nativeWithdrawAndHookStillWork` (functionality) | PASS: deposit 1 ETH, query with and without the hook returns 1 ETH, withdraw pays 1 ETH; ERC-20 vault still reports `balanceOf` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed vault. "Go to the fix" stops on `getLiquidAssets` returning the vault ETH balance instead of calling `balanceOf` on the native sentinel.

# Tapioca DAO — AaveStrategy setMultiSwapper bricks compound

> **Vulnerability classes:** vuln/wrong-condition · vuln/access-roles · vuln/permanent

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC:
> [test/27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co.sol](test/27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co.md -->
<!-- date: 2023-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — after swapper upgrade, `compound()` reverts; rewards stuck and withdraw paths that compound first break |
| **Protocol** | [Tapioca DAO](https://tapioca.xyz) |
| **Vulnerable code** | `AaveStrategy.setMultiSwapper` — updates pointer without approve |
| **Bug class** | Incomplete admin setter / missing allowance transfer |
| **Finding** | Code4rena — Tapioca, 2023-07 · #27529 · reporter **carrotsmuggler** |
| **Report** | [code4rena.com/reports/2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co.md) |
| **Status** | Confirmed by Tapioca (dup #222) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Constructor approves the initial multiSwapper for rewardToken.
2. `setMultiSwapper` only stores the new address.
3. New swapper has zero allowance → `compound` transferFrom fails → withdrawals that compound first brick.

## The vulnerable code

```solidity
function setMultiSwapper(address _swapper) external onlyOwner {
    emit MultiSwapper(address(swapper), _swapper);
    // @> VULN: no approve / revoke
    swapper = ISwapper(_swapper);
}
```

**Fix:** revoke old allowance, assign, approve new (as in ConvexTricryptoStrategy).

## Root cause

Allowance is treated as constructor-only setup, but the swapper is mutable.

## Attack walkthrough

1. Strategy holds 100 AAVE rewards; initial swapper is approved.
2. Owner upgrades multiSwapper (routine ops).
3. Anyone calling `compound` reverts; rewards remain unswapped; WETH balance stays 0.

## Diagrams

```mermaid
flowchart LR
  A[Constructor approve old swapper] --> B[setMultiSwapper new]
  B --> C[New swapper allowance = 0]
  C --> D[compound transferFrom reverts]
  D --> E[Rewards stuck / withdraw path bricked]
```

## Impact

Broken compounding and withdraw liveness after any legitimate swapper upgrade — permanent fund impairment until emergency re-approve.

## Taxonomy

- genome: wrong-condition, permanent, access-roles, fot-slippage, liquidation-underwater, oracle-freshness
- sector: dex, governance, lending, token, vault
- severity: high
- platform: code4rena

## Fix

**Move rewardToken allowance onto the new swapper.** `setMultiSwapper` now clears the old swapper's `rewardToken` allowance and approves the new swapper for `type(uint256).max`. That is the only change: the storage layout and the external interface stay the same.

```diff
-    /// @dev Verbatim reduction of the broken setter (no approve/revoke).
+    /// @dev Move the infinite rewardToken allowance from the old swapper to the new one.
     function setMultiSwapper(address _swapper) external onlyOwner {
         emit MultiSwapper(address(swapper), _swapper);
-        // @> VULN: updates pointer only — never approve(_swapper) / revoke old.
-        // FIX: rewardToken.approve(address(swapper), 0); swapper = ISwapper(_swapper);
-        //      rewardToken.approve(_swapper, type(uint256).max);
+        rewardToken.approve(address(swapper), 0);
         swapper = ISwapper(_swapper);
+        rewardToken.approve(_swapper, type(uint256).max);
     }
```

**Why it stops the exploit.** The harm is an owner upgrade that leaves the new swapper with zero `rewardToken` allowance, so `compound`'s `transferFrom` reverts and the strategy's 100 AAVE stays unswapped. With the fix the same upgrade approves the new swapper, `compound` pulls the 100 AAVE and mints 100 WETH, and `Exploit.run`'s check that compound must revert fails with `harm: compound must revert after swapper change`. The run rolls back, so the strategy still holds 100 AAVE and 0 WETH. Calling the upgrade from the owner after that and then `compound` turns those 100 AAVE into 100 WETH.

**Provenance.** This is the mitigation from [Code4rena H-39](https://github.com/code-423n4/2023-07-tapioca-findings/issues/990) (carrotsmuggler; selected for the [2023-07-tapioca report](https://code4rena.com/reports/2023-07-tapioca)). Tapioca confirmed the duplicate ([#222](https://github.com/code-423n4/2023-07-tapioca-findings/issues/222), 0xRektora). That thread records no fix commit. The recommended body is the setter already used by `ConvexTricryptoStrategy` in the same audit tree: `rewardToken.approve(address(swapper), 0)`, assign the pointer, then `rewardToken.approve(_swapper, type(uint256).max)`. The NatSpec on the function is updated so the patched source does not still describe the setter as having no approve.

**Verified with Foundry.** The patched copy is [patch/src/test/27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co.sol](patch/src/test/27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co.sol); [test/27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co_patch.sol](test/27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co_patch.sol) runs the same `Exploit` against it.

```bash
cd 27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_setMultiSwapper_bricks_compound` (control, original code) | PASS: `compoundBroken` is true and the strategy still holds 100 AAVE |
| `test_old_swapper_would_work` (control, original code) | PASS: the constructor swapper compounds 50 AAVE into 50 WETH |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `harm: compound must revert after swapper change`; after rollback the strategy holds 100 AAVE and 0 WETH; the same upgrade then compounds 100 AAVE into 100 WETH |
| `test_patched_swapperChangeStillCompounds` (functionality) | PASS: constructor swapper compounds 50 AAVE; after `setMultiSwapper` the new swapper compounds 100 AAVE (150 WETH total) and a non-owner call reverts with `owner` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed setter. "Go to the fix" stops on `rewardToken.approve(_swapper, type(uint256).max)`, the allowance the new swapper needs.

## Sources

- [AuditVault finding #27529](https://github.com/Auditware/AuditVault/blob/main/findings/27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co.md)
- [Code4rena report 2023-07-tapioca](https://code4rena.com/reports/2023-07-tapioca)
- Reduced from Tapioca AaveStrategy.sol setMultiSwapper (2023-07 contest)

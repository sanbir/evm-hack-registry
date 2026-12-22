# Regnum Aurum: liquidations call Curve with the wrong function signature

> **Vulnerability classes:** `vuln/input-validation/wrong-type` · `vuln/logic/liquidation-logic`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66507-h-06-liquidation-failure-due-to-incorrect-interface-signatur.md -->
<!-- date: 2025-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Liquidation reverts. 1000 of debt stays open and 100 of collateral is not seized |
| **Vulnerable contract** | `LiquidationSwap._swap` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | int128 Curve selector against a uint256 Twocrypto-NG pool |

## TL;DR

`LiquidationSwap` calls `get_dy(int128,int128,uint256)` and `exchange(int128,int128,uint256,uint256)`. Curve Twocrypto-NG implements `get_dy(uint256,uint256,uint256)` and `exchange(uint256,uint256,uint256,uint256,address)`. The selectors do not match, so `liquidateBorrower` reverts before it can clear debt or move collateral. A borrower with 1000 of debt and 100 of collateral cannot be liquidated. The stability pool's seized total stays 0. The same pool, called with the uint256 interface, clears the debt and seizes the 100 collateral.

## Background

Pashov Audit Group's Regnum Aurum review of 26 June 2025, finding H-06. The in-contract `ILiquidityPool` interface is the older Curve shape. The deployment target is Twocrypto-NG, whose Vyper signatures use `uint256` indexes and add a `receiver` argument to `exchange`.

## The vulnerable code

```solidity
function _swap(address sender, uint256 amount) internal {
    uint256 expectedDy = liquidityPool.get_dy(1, 0, amount); // @> VULN: int128 selector
    if (expectedDy == 0) revert InvalidExchange();
    uint256 minDy = enableSlippageProtection ? (expectedDy * (10000 - slippageProtectionBps)) / 10000 : 0;
    liquidityPool.exchange(1, 0, amount, minDy);
}
```

The pool in this reduction only exposes the Twocrypto-NG signatures. `get_dy` reverts, so `exchange` is never reached. The debt write sits after `_swap` and does not run.

The fix is to call `get_dy(uint256,uint256,uint256)` and `exchange(uint256,uint256,uint256,uint256,address)`.

## Root cause

The call is encoded for a different function than the one deployed at the pool. Every liquidation depends on that call, so every liquidation reverts.

## Preconditions

- `liquidityPool` is a Twocrypto-NG pool, not an int128 stableswap.
- A borrower owes 1000. The liquidation contract holds 100 of their collateral.
- `enableSlippageProtection` is true. The value does not matter, because `get_dy` reverts first.

## Attack walkthrough

1. The liquidator calls `liquidateBorrower` for the 1000 debt.
2. `_swap` calls `get_dy` with the int128 selector.
3. The pool has no such function. The call reverts.
4. Debt is still 1000. `stability.seized` is 0. The 100 collateral is still on the liquidation contract.
5. The control uses the uint256 interface. Debt goes to 0 and the stability pool is credited 100.

## Diagrams

```mermaid
flowchart TD
    A["Liquidator calls liquidateBorrower"] --> B["VULN get_dy is encoded with int128 indexes"]
    B --> C["Twocrypto-NG has no matching selector"]
    C --> D["The call reverts before debt is cleared"]
    D --> E["1000 debt stays open"]
    E --> F["Stability pool seizes none of the 100 collateral"]
```

## Impact

The position cannot be liquidated. The protocol still records 1000 of debt, and the 100 of collateral that should have gone to the stability pool stays where it is. Repeating the call reverts the same way, so underwater debt accumulates for as long as the pool is Twocrypto-NG. The corrected interface liquidates this position in one call.

## Fix

**Call Twocrypto-NG with its uint256 get_dy and 5-argument exchange.** `ILiquidityPool` now
declares `get_dy(uint256,uint256,uint256)` and `exchange(uint256,uint256,uint256,uint256,address)`,
and `_swap` passes `address(this)` as the receiver. Nothing else changes: the storage layout,
`LiquidationSwap`'s external functions and the slippage calculation are as before.

```diff
 interface ILiquidityPool {
-    function exchange(int128 i, int128 j, uint256 dx, uint256 min_dy) external returns (uint256);
-    function get_dy(int128 i, int128 j, uint256 dx) external view returns (uint256);
+    function exchange(uint256 i, uint256 j, uint256 dx, uint256 min_dy, address receiver) external returns (uint256); // FIX: Twocrypto-NG signature
+    function get_dy(uint256 i, uint256 j, uint256 dx) external view returns (uint256); // FIX: uint256 indexes
 }
 ...
     function _swap(address, uint256 amount) internal {
-        uint256 expectedDy = liquidityPool.get_dy(1, 0, amount); // @> VULN: [S3] int128 get_dy selector does not exist on Twocrypto-NG.
+        uint256 expectedDy = liquidityPool.get_dy(1, 0, amount); // FIX: [S3] uint256 get_dy selector, as Twocrypto-NG implements it.
         // FIX: get_dy(uint256,uint256,uint256) and exchange(..., address receiver).
         if (expectedDy == 0) revert InvalidExchange();
         uint256 minDy = enableSlippageProtection ? (expectedDy * (10000 - slippageProtectionBps)) / 10000 : 0;
-        liquidityPool.exchange(1, 0, amount, minDy);
+        liquidityPool.exchange(1, 0, amount, minDy, address(this)); // FIX: 5-argument exchange with the receiver
     }
```

**Why it stops the exploit.** The harm is a liquidation that cannot complete: the int128 `get_dy`
selector does not exist on the pool, so `liquidateBorrower` reverts and the 1000 debt stays open.
With the fix, `get_dy(1, 0, 1000)` returns 1000, `exchange` runs with `minDy` 990 and sends the
1000 output coin to `LiquidationSwap`, the debt is set to 0 and the 100 collateral is credited to
the stability pool. The run's check that the liquidation reverted (`require(reverted)`) now fails
with `liquidation should revert` and the run is rolled back. The same call made on its own clears
the debt and leaves `seized` at 100.

**Provenance.** Pashov's 26 June 2025 review marks H-06 Resolved and recommends the Twocrypto-NG
interface; it links no fix commit, and the protocol's repository is private. Pashov's next Regnum
Aurum review
([12 August 2025](https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-08-12.md),
finding L-01) quotes the shipped call as `liquidityPool.exchange(1, 0, amount, minDy, address(this))`,
the 5-argument exchange with `LiquidationSwap` as the receiver. The patch adopts that interface
change. That later version also derives `minDy` from `pricePerShare()`; that is a separate change
and is not part of this patch, so `minDy` still comes from `get_dy`, now called with the uint256 selector.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66507-h-06-liquidation-failure-due-to-incorrect-interface-signatur.sol](patch/src/test/66507-h-06-liquidation-failure-due-to-incorrect-interface-signatur.sol);
[test/66507-h-06-liquidation-failure-due-to-incorrect-interface-signatur_patch.sol](test/66507-h-06-liquidation-failure-due-to-incorrect-interface-signatur_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_liquidation_reverts_and_debt_remains` (control, original code) | PASS: liquidation reverts, debt 1000, seized 0, 100 collateral stays on `LiquidationSwap` |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `liquidation should revert`; the same call then succeeds: debt 0, seized 100, 1000 output coin received by `LiquidationSwap` |
| `test_patched_liquidationSwapsThroughTwocryptoNg` (functionality) | PASS: a 250 liquidation swaps exactly 250 to `LiquidationSwap`, clears the debt and seizes 40 collateral; a zero quote still reverts with `InvalidExchange` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed contract. "Go to the fix" stops on the `get_dy` call, which now answers
instead of reverting.

## How to reproduce

```bash
cd 66507-h-06-liquidation-failure-due-to-incorrect-interface-signatur_exp
forge test -vv
```

`test_exploit_liquidation_reverts_and_debt_remains` asserts the revert, the 1000 debt, and a seized total of 0. `test_control_uint256_interface_liquidates` asserts the debt is cleared and 100 collateral is seized. Output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66507-h-06-liquidation-failure-due-to-incorrect-interface-signatur.md
- Report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-06-26.md
- Twocrypto-NG exchange: https://github.com/curvefi/twocrypto-ng/blob/main/contracts/main/Twocrypto.vy

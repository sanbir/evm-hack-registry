# Zaros liquidation drops positive unrealized PnL and pays the liquidator only the collateral

> **Vulnerability classes:** vuln/logic/unrealized-pnl · vuln/defi/liquidation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37975-positive-pnl-is-lost-for-all-parties-when-liquidating-an-acc.md -->
<!-- date: 2024-07 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 300 USDZ of positive PnL is discarded. The liquidator is paid 900 instead of 1100, and the account is left at 0 instead of 100 |
| **Vulnerable contract** | `Engine.liquidate` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` at `0x15452ec016c4dc8c549e7fe6ff4b26324ea8b7a4` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-07 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Liquidation deducts collateral without minting positive unrealized PnL |

```mermaid
flowchart TD
    A["Account has 900 collateral and +300 unrealized PnL"] --> B["Maintenance requirement is 1100"]
    B --> C["VULN liquidation ignores the PnL and takes all 900"]
    C --> D["PnL is stored as 0 and the liquidator receives 900"]
    B --> E["Control mints the 300 onto collateral first"]
    E --> F["Liquidator receives 1100 and the account keeps 100"]
```

## TL;DR

`liquidate` reads unrealized PnL and then deducts maintenance from collateral only. The positive PnL is never minted.

The account has 900 collateral and +300 PnL. Maintenance is 1100. The vulnerable call treats 900 as the whole balance, transfers that 900 to the liquidator, and stores PnL as 0. The 300 is gone. The account balance is 0.

The fixed call mints 300 USDZ onto the account first. Collateral becomes 1200. It then transfers the 1100 maintenance and leaves 100.

## The vulnerable code

```solidity
int256 pnl = unrealizedPnl[user];
uint256 col = collateral[user];
uint256 margin = col;
require(requiredMaintenance > margin, "healthy");
require(requiredMaintenance > margin && pnl > 0, "healthy");
usdz.transfer(msg.sender, take); // @> VULN: pays the 900 collateral; the +300 PnL was never minted
```

The quoted `liquidateAccounts` path loads unrealized PnL, checks maintenance against margin, and calls `deductAccountMargin` without the mint that `SettlementBranch` performs for a positive PnL.

## Impact

300 USDZ of positive PnL is not minted and is not paid. The liquidator receives 900 instead of 1100. The account is emptied instead of keeping 100.

## Fix

**Mint the positive PnL onto the account before deducting the maintenance margin.** `liquidate`
now mints a positive `unrealizedPnl` as USDZ and credits it to the account's collateral, then
deducts the maintenance margin (at most the balance) instead of the bare collateral. The storage
layout and the interface are unchanged.

```diff
         require(requiredMaintenance > margin && pnl > 0, "healthy");
-        uint256 take = col;
+        if (pnl > 0) {
+            // FIX: realize the positive PnL first: mint it as USDZ and credit it to the account
+            usdz.mint(address(this), uint256(pnl));
+            col += uint256(pnl);
+        }
+        uint256 take = col < requiredMaintenance ? col : requiredMaintenance; // FIX: deduct the maintenance, at most the balance
         collateral[user] = col - take;
         unrealizedPnl[user] = 0;
         lastTake = take;
-        usdz.transfer(msg.sender, take); // @> VULN: pays the 900 collateral; the +300 PnL was never minted
+        usdz.transfer(msg.sender, take); // pays the maintenance out of collateral plus the minted PnL
     }
```

**Why it stops the exploit.** The loss comes from deducting the 1100 maintenance from the 900
collateral alone while the +300 PnL is cleared. With the fix the 300 is minted first, so the
balance is 1200. The liquidator is paid the full 1100 and the account keeps 100. The run's check
that the account was wiped (`require(engine.collateral(USER) == 0)`) reverts with
`collateral wiped`, the whole run is rolled back, and no LOST-PNL is marked.

**Provenance.** This is the recommendation in 0xStalin's CodeHawks finding: do what
`SettlementBranch._fillOrder` does for a positive PnL, that is deposit it as USDZ into the trading
account and mint the same USDZ to the engine, before `deductAccountMargin` runs. No Zaros fix
commit for this finding was found. The later `LiquidationBranch` in
[Cyfrin/2025-01-zaros-part-2](https://github.com/Cyfrin/2025-01-zaros-part-2/blob/main/src/perpetuals/branches/LiquidationBranch.sol)
still has no mint; it passes `|unrealized PnL| + maintenance` to `deductAccountMargin`, which is a
different change. The model's `take = col` stands for "deduct maintenance from a balance that is
below it". Once the PnL is credited the balance can exceed the maintenance, so the patch takes
`min(maintenance, balance)`, the amount `deductAccountMargin` deducts.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37975-positive-pnl-is-lost-for-all-parties-when-liquidating-an-acc.sol](patch/src/test/37975-positive-pnl-is-lost-for-all-parties-when-liquidating-an-acc.sol);
[test/37975-positive-pnl-is-lost-for-all-parties-when-liquidating-an-acc_patch.sol](test/37975-positive-pnl-is-lost-for-all-parties-when-liquidating-an-acc_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_discards_300_pnl_and_pays_only_collateral` (control, original code) | PASS: account emptied, liquidator receives 900, 300 LOST-PNL marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `collateral wiped`; the same liquidation pays 1100, the account keeps 100, PnL realized |
| `test_patched_liquidationPaysMaintenanceAndKeepsSurplus` (functionality) | PASS: 500 + 100 PnL against 1000 maintenance pays 600; 900 + 300 against 1000 pays 1000 and leaves 200; a healthy account reverts with `healthy` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed engine. "Go to the fix" stops on the mint of the +300 PnL.

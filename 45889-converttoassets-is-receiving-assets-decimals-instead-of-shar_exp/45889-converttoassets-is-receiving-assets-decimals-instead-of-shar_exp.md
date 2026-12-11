# Vaultcraft — performance fee prices 1e6 shares instead of one 18-decimal share

> **Vulnerability classes:** `vuln/arithmetic/decimal-mismatch` · `vuln/logic/fee-calculation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45889-converttoassets-is-receiving-assets-decimals-instead-of-shar.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Protocol** | Vaultcraft |
| **Finding** | Zokyo, AuditVault 45889 |
| **Vulnerable code** | `_accruedPerformanceFee` calls `convertToAssets` |
| **Harm** | Fee taken is 0 and the depositor redeems 2000 USDC. The control pays the fee recipient 100 USDC. |
| **Chain** | local synthetic |

## TL;DR

The performance fee asks `convertToAssets` for the assets behind `10 ** asset.decimals()` shares. USDC has 6 decimals, so that is 1e6 shares, not one 18-decimal share. On a vault with 2000 USDC and 1000e18 shares, that unit rounds to 0 and sits under the high-water mark of 1 USDC per share. No fee is taken. The depositor redeems all 2000 USDC. Pricing `1e18` shares yields 2 USDC, and 10 percent of the profit is 100 USDC to the fee recipient.

## The vulnerable code

```solidity
uint256 shareValue = convertToAssets(10 ** asset.decimals());
```

The finding's recommendation is to pass one share, `10 ** 18`, not one asset unit.

## Root cause

`convertToAssets` expects a share amount. The call passes an asset decimal scale. For a 6-decimal asset and 18-decimal shares the two units differ by 1e12, and the fee math compares the result with a high-water mark stored per 1e18 shares.

## Preconditions

`totalAssets` is 2000e6. `totalSupply` is 1000e18. `highWaterMark` is 1e6, meaning 1 USDC per whole share. The performance fee is 10 percent of the per-share profit. One whole share is worth 2 USDC.

## Attack walkthrough

1. `takeFee` calls `_accruedPerformanceFee`.
2. `convertToAssets(1e6)` returns 0. `convertToAssets(1e18)` returns 2e6.
3. 0 is not above the high-water mark, so the fee is 0 and the fee recipient is not paid.
4. The depositor redeems and receives 2000e6 USDC.
5. The control vault prices `1e18` shares, transfers 100e6 USDC to the fee recipient, and leaves 1900e6 for the depositor.

## Diagrams

```mermaid
flowchart TD
    A["2000 USDC and 1000e18 shares"] --> B["VULN: convertToAssets of 1e6 shares"]
    B --> C["Share value rounds to 0"]
    C --> D["Fee is 0 and depositor redeems 2000"]
    D --> E["One whole share pays a 100 USDC fee"]
```

## Impact

The fee recipient is paid 0 instead of 100 USDC. The depositor redeems 2000 USDC, which includes that unpaid fee. The control pays the recipient 100 USDC and the depositor 1900 USDC.

## Remediation

Pass `10 ** 18`, or the vault's own share decimals, into `convertToAssets`. Keep the high-water mark in that same unit.

## Fix

**Price one 18-decimal share in the performance fee.** `_accruedPerformanceFee` now calls
`convertToAssets(10 ** 18)`, one whole share, and scales the fee by the same 1e18 share unit,
instead of using `10 ** asset.decimals()` (1e6 for USDC) in both places. Storage layout, the
interface and the control vault's branch are unchanged.

```diff
     function _accruedPerformanceFee() public view returns (uint256) {
         uint256 shareValue;
         if (!shareUnit) {
-            // @> VULN: 10**asset.decimals() shares are priced, not one 18-decimal share
-            shareValue = convertToAssets(10 ** uint256(asset.decimals()));
+            // FIX: price one 18-decimal share, the unit highWaterMark is kept in
+            shareValue = convertToAssets(10 ** uint256(18));
         } else {
             shareValue = convertToAssets(10 ** uint256(18));
         }
         if (shareValue <= highWaterMark) return 0;
         uint256 profit = shareValue - highWaterMark;
-        uint256 unit = shareUnit ? uint256(1e18) : 10 ** uint256(asset.decimals());
+        uint256 unit = 1e18; // FIX: shareValue is per 1e18 shares in both branches
         return profit * totalSupply / unit * PERF_BPS / 10_000;
     }
```

**Why it stops the exploit.** The bug made the share value 0: `convertToAssets(1e6)` on 2000 USDC
and 1000e18 shares rounds down to 0, which is under the 1 USDC high-water mark, so `takeFee`
charged nothing and the depositor redeemed the unpaid fee. With the fix one share is worth 2 USDC,
1 USDC of profit per share, and the fee is 1 USDC x 1000e18 / 1e18 x 10 percent = 100 USDC, paid
to the fee recipient. The PoC's `run()` requires the buggy fee of 0, so it now reverts with
`buggy fee was not zero` and the vault keeps its 2000 USDC.

**Provenance.** Zokyo recommends passing one share instead of one asset to `convertToAssets()`
([report](https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-12-31-VaultCraft.md)).
The finding is marked Acknowledged and the report records no fix commit. VaultCraft's earlier
Popcorn vaults (`Popcorn-Limited/monorepo`, `src/vault/Vault.sol`) already priced
`convertToAssets(1e18)` and kept the profit per 1e18 shares. Changing only the `convertToAssets`
argument is not enough in this model: the fee line also divided by `10 ** asset.decimals()`, so it
would charge 100e18 USDC wei and underflow `totalAssets`. Both lines move to the share unit, as the
write-up's Remediation also asks.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45889-converttoassets-is-receiving-assets-decimals-instead-of-shar.sol](patch/src/test/45889-converttoassets-is-receiving-assets-decimals-instead-of-shar.sol);
[test/45889-converttoassets-is-receiving-assets-decimals-instead-of-shar_patch.sol](test/45889-converttoassets-is-receiving-assets-decimals-instead-of-shar_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: fee 0, depositor redeems 2000 USDC; control vault pays 100 USDC and redeems 1900 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: accrued fee is 100 USDC, `run()` reverts with `buggy fee was not zero`; vault keeps 2000 USDC, fee recipient and depositor get nothing |
| `test_patched_feeTakenThenRedeem` (functionality) | PASS: `takeFee` pays 100 USDC, the same as the control vault; the depositor redeems 1900 USDC |
| `test_patched_noFeeAtOrBelowHighWaterMark` (functionality) | PASS: at 1 USDC per share no fee is taken; at 1.1 USDC per share the fee is 10 USDC |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the fee line that now scales by one
18-decimal share, right after `convertToAssets(1e18)` returned 2 USDC.

## How to reproduce

```bash
cd 45889-converttoassets-is-receiving-assets-decimals-instead-of-shar_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45889-converttoassets-is-receiving-assets-decimals-instead-of-shar.md
- Zokyo report: https://github.com/solodit/solodit_content/blob/main/reports/Zokyo/2024-12-31-VaultCraft.md

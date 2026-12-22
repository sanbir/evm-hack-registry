# BasisOS: clamping the close-all sentinel buys back 900 of a 1,000 redemption

> **Vulnerability classes:** vuln/logic/sentinel-clamp · vuln/defi/redemption-buyback

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62397-loglab-10-unable-to-redeem-all-user-shares-or-sell-all-produ.md -->
<!-- date: 2024-11 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Redeemer receives 100 of 1,000 ASSET. 900 is bought back onto the spot |
| **Vulnerable contract** | `BasisStrategy._adjustPosition` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-11 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `type(uint256).max` close-all size is clamped, so the fill looks short |

## TL;DR

A full redemption sets the hedge decrease to `type(uint256).max`. `_adjustPosition` clamps every non-zero size to `decreaseSizeMax`. With that cap at 10,000, the stored request is 10,000 instead of the sentinel. The agent closes the real 1,000 position. The deviation is -9,000, so `1,000 * 9,000 / 10,000 = 900` ASSET is transferred back to the spot and bought. The redeemer receives 100. If `decreaseSizeMax` is `type(uint256).max`, the sentinel survives and the redeemer receives 1,000.

## Background

Hexens, November 2024, BasisOS / Logarithm basis strategy, LOGLAB-10. `spotSellCallback` uses `type(uint256).max` as the close-all signal for both size and collateral. `_afterDecreasePosition` copies the agent's actual fill over that sentinel before the deviation check. The clamp in `_adjustPosition` destroys the signal whenever `decreaseSizeMax` is any smaller value. The fix is to skip the clamp when the size is `type(uint256).max`.

## The vulnerable code

```solidity
recordedMax = max;
// @> VULN: the close-all sentinel is clamped to decreaseSizeMax, so it is no longer type(uint256).max
clampedSize = _clamp(min, sizeDeltaInTokens, max);
```

The buyback then uses the clamped request:

```solidity
revertedAmt = pending * sizeDeviationAbs / requestSize;
```

## Root cause

`type(uint256).max` means "close whatever the position actually is". Treating it as a numeric size and capping it makes a full fill look like an under-fill against a much larger request.

## Preconditions

- Users are redeeming everything, so vault supply is 0 and the close-all branch runs.
- `decreaseSizeMax` is 10,000. The hedge position and the sale proceeds are 1,000.
- The response deviation threshold is 100 bps. A 90 percent gap exceeds it.
- The agent reports the real decrease of 1,000, which is the whole position.

## Attack walkthrough

1. `decreaseSizeMax` is stored as 10,000. The strategy holds 1,000 ASSET of sale proceeds.
2. `spotSellCallback` sets the size sentinel to `type(uint256).max`.
3. The clamp stores 10,000. The sentinel branch in `_afterDecreasePosition` does not run.
4. Deviation is 1,000 - 10,000. The negative branch buys 900 back on the spot.
5. The redeemer is transferred 100.
6. The control uses `decreaseSizeMax = type(uint256).max`. The clamp returns the sentinel, the request is replaced by the 1,000 fill, and the redeemer receives 1,000.

## Diagrams

```mermaid
flowchart TD
    A["Full redeem sets size to uint256 max"] --> B["VULN clamp writes decreaseSizeMax 10000"]
    B --> C["Stored request is no longer the sentinel"]
    C --> D["Agent closes the real 1000 position"]
    D --> E["Deviation is -9000 and exceeds the threshold"]
    E --> F["900 ASSET is bought back on the spot"]
    F --> G["Redeemer receives 100"]
    A --> H["Control cap is uint256 max"]
    H --> I["Sentinel survives and request becomes 1000"]
    I --> J["Redeemer receives 1000"]
```

## Impact

The redeemer is paid 100 ASSET of a 1,000 ASSET redemption. 900 ASSET is back on the spot, so the hedge is closed and the spot is open again. The same close with `decreaseSizeMax` equal to `type(uint256).max` pays the full 1,000 and buys nothing back.

## Remediation

Do not clamp `sizeDeltaInTokens` when it equals `type(uint256).max`. The close-all branch in `_afterDecreasePosition` can then replace the sentinel with the agent's actual fill before the deviation check.

## Fix

**Do not clamp the close-all sentinel to decreaseSizeMax.** `_adjustPosition` skips the
`decreaseSizeMinMax` clamp when `sizeDeltaInTokens` is `type(uint256).max`, so the stored request
keeps the close-all sentinel. Ordinary sizes are clamped as before. No state variable, function
or other contract changes.

```diff
     function _adjustPosition(uint256 sizeDeltaInTokens, uint256 collateralDeltaAmount, bool isIncrease) internal {
-        if (sizeDeltaInTokens > 0) {
+        if (sizeDeltaInTokens > 0 && sizeDeltaInTokens != type(uint256).max) { // FIX: never clamp the close-all sentinel
             uint256 min;
             uint256 max;
             if (isIncrease) {
                 min = 0;
                 max = 0;
             } else {
                 (min, max) = hedge.decreaseSizeMinMax();
             }
             recordedMax = max;
-            // @> VULN: the close-all sentinel is clamped to decreaseSizeMax, so it is no longer type(uint256).max
-            clampedSize = _clamp(min, sizeDeltaInTokens, max);
+            sizeDeltaInTokens = _clamp(min, sizeDeltaInTokens, max);
         }
+        clampedSize = sizeDeltaInTokens; // the stored request: clamped size, or type(uint256).max to close all
         storedCollateral = collateralDeltaAmount;
     }
```

**Why it stops the exploit.** The 900 buyback needs the stored request to be 10,000 instead of
the sentinel. With the fix the request stays `type(uint256).max`, so `afterDecrease` replaces it
with the agent's 1,000 fill. The deviation is 0, nothing is bought back on the spot, and the
redeemer is paid the full 1,000. The `Exploit`'s own check that the sentinel was clamped then
fails, so `run()` reverts with `clamped` and nothing is locked.

**Provenance.** This is Hexens' remediation for LOGLAB-10 in the
[BasisOS report](https://github.com/solodit/solodit_content/blob/main/reports/Hexens/2024-11-25-BasisOS.md):
`if (sizeDeltaInTokens > 0 && sizeDeltaInTokens != type(uint256).max)`. The report marks the issue
Fixed, but the BasisOS contracts are not in a public repository, so the shipped commit could not
be checked. In the real contract the clamp reassigns `sizeDeltaInTokens` and the request is
stored after the branch. This model stored the clamp result inside the branch, so the patch also
moves that store after the branch. Without that move, a skipped clamp would leave the request
unset.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62397-loglab-10-unable-to-redeem-all-user-shares-or-sell-all-produ.sol](patch/src/test/62397-loglab-10-unable-to-redeem-all-user-shares-or-sell-all-produ.sol);
[test/62397-loglab-10-unable-to-redeem-all-user-shares-or-sell-all-produ_patch.sol](test/62397-loglab-10-unable-to-redeem-all-user-shares-or-sell-all-produ_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_close_all_buys_back_900` (control, original code) | PASS: 900 bought back on the spot, redeemer receives 100, 900 LOCKED |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `clamped`; spot 0, 0 LOCKED. The same close without the `Exploit`'s checks pays the redeemer 1,000 and buys back 0 |
| `test_patched_uncappedFullRedemptionUnchanged` (functionality) | PASS: with `decreaseSizeMax` of `type(uint256).max` the redeemer still receives 1,000 |
| `test_patched_ordinaryDecreaseStillClamped` (functionality) | PASS: a 20,000 decrease is still clamped to 10,000, 500 is unchanged, the sentinel is kept |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed strategy. "Go to the fix" stops on the `_adjustPosition` condition
that now skips the clamp for the close-all sentinel.

## How to reproduce

```bash
cd 62397-loglab-10-unable-to-redeem-all-user-shares-or-sell-all-produ_exp
forge test -vv
```

`test_exploit_close_all_buys_back_900` asserts a 900 spot balance, a 100 redeemer balance, and a 900 LOCKED marker. `test_control_max_decrease_pays_the_full_1000` asserts a 1,000 redeemer balance and an empty spot.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62397-loglab-10-unable-to-redeem-all-user-shares-or-sell-all-produ.md
- Report: https://github.com/solodit/solodit_content/blob/main/reports/Hexens/2024-11-25-BasisOS.md

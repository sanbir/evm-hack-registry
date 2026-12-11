# gTrade charges a v9 close -1e8 of skew (1,000 DAI) instead of 0

> **Vulnerability classes:** vuln/logic/price-calculation · vuln/defi/price-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58129-h-02-gettradeskewpriceimpactp-function-ignores-trade-contrac.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | A v9 close pays 1,000 DAI of skew impact. The version-aware charge is 0 |
| **Vulnerable contract** | `PriceImpact.getTradeSkewPriceImpactP` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Skew divider ignores contract version |

## TL;DR

`getTradeSkewPriceImpactP` always divides the skew by 2. It never reads the trade's contract version. A long close of 100,000 USD on a flat book has raw skew -2e8 (2%). After the hardcoded division the close is charged -1e8 (1%), and the fill is 1,000 DAI worse. Trades opened before version 10 were not charged skew on the way in, so the close should return 0. The control reads `contractsVersion` and returns 0 for that close, taking no fill.

## Background

Pashov Audit Group reviewed Gains Network gTrade on 26 May 2025 (H-02). Skew price impact was introduced with contract version 10. Closing a trade opened earlier still runs the new formula and pays half the skew, even though the open did not pay the other half.

## The vulnerable code

```solidity
int256 raw = _getTradePriceImpactP(0, int256(tradeOpenInterestUsd) * tradeSkewMultiplier, DEPTH);

// @> VULN: divider is hardcoded to 2. The trade's contract version is never consulted.
int256 priceImpactDivider = int256(2);
priceImpactP = raw / priceImpactDivider;
```

The control includes the trade version:

```solidity
if (contractsVersion < 10 && !open) {
    priceImpactP = 0;
}
```

## Root cause

The production function has no `contractsVersion` argument. `priceImpactDivider` is the constant 2 so that open and close each pay half. That split is wrong for a trade whose open used an older contract: the close still pays the new half, and nothing in the function can see that the open did not.

## Preconditions

- The trade's contract version is 9, below 10.
- The close is a long, so the skew multiplier is -1.
- Pair skew depth is 5,000,000 USD and the book is otherwise flat.
- Trade open interest is 100,000 USD.

## Attack walkthrough

1. The trader closes the v9 long for 100,000 USD.
2. Raw impact is (0 - 100,000e18) * 1e10 / 5,000,000e18 = -2e8.
3. The divider is set to 2 without reading version 9.
4. Charged impact is -2e8 / 2 = -1e8. The correct legacy close impact is 0.
5. Fill taken is 100,000e18 * 1e8 / 1e10 = 1,000 DAI.
6. The control is called with the same version and the same close flag. It returns 0 and takes 0 DAI.

## Diagrams

```mermaid
flowchart TD
    A["Close a v9 long of 100000 USD"] --> B["Raw skew impact is -2e8"]
    B --> C["Divider is hardcoded to 2"]
    C --> D["Charged impact is -1e8 instead of 0"]
    D --> E["Extra fill of 1000 DAI is pulled"]
    E --> F["Control reads version 9 and returns 0"]
```

## Impact

The trader's close is filled 1,000 DAI worse than a version-aware close. The book collects that 1,000 DAI. The impact that should have been 0 is -1e8.

## Fix

**Make the skew impact depend on the trade's contract version.** The two version branches of
`getTradeSkewPriceImpactP` drop the `useVersion &&` term, so every book reads `contractsVersion`:
a close of a trade opened before version 10 pays 0 skew, increasing such a trade pays the full
skew, and only v10+ trades use the divider of 2. Nothing else changes: `useVersion` stays as a
(now unused) state variable, so the storage layout, constructor and interface are as before.

```diff
         int256 raw = _getTradePriceImpactP(0, int256(tradeOpenInterestUsd) * tradeSkewMultiplier, DEPTH);
 
-        if (useVersion && contractsVersion < 10 && !open) {
+        if (contractsVersion < 10 && !open) { // FIX: a pre-v10 trade paid no skew on open, so its close pays 0
             priceImpactP = 0;
-        } else if (useVersion && contractsVersion < 10 && open) {
+        } else if (contractsVersion < 10 && open) { // FIX: increasing a pre-v10 trade pays the full skew
             priceImpactP = raw;
         } else {
-            // @> VULN: divider is hardcoded to 2. The trade's contract version is never consulted.
+            // v10+ trades: half the skew on open, half on close.
             int256 priceImpactDivider = int256(2);
             priceImpactP = raw / priceImpactDivider;
         }
```

**Why it stops the exploit.** The harm is the v9 long close of 100,000 USD being charged half the
raw skew of -2e8, that is -1e8, and a 1,000 DAI fill. With the fix the close takes the pre-v10
branch: impact is 0, the fill is 0 and `transferFrom` is never called. The run's check that half
the skew was charged (`require(impactVuln == CHARGED)`) reverts with `half skew was not charged`,
the run is rolled back and the book holds 0 DAI. The same close sent directly by a trader returns
0 and leaves the trader's 1,000 DAI untouched.

**Provenance.** Pashov Audit Group's recommendation for H-02
([report](https://github.com/pashov/audits/blob/master/team/md/GainsNetwork-security-review_2025-05-26.md)):
charge no skew impact when closing trades opened before contract version 10, and the full skew
impact when increasing them. The report lists a fixes-review commit in
`GainsNetwork-org/gTrade-contracts`, but that repository is not public, so the shipped code could
not be compared. The patch applies the recommendation to the model's version branches.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58129-h-02-gettradeskewpriceimpactp-function-ignores-trade-contrac.sol](patch/src/test/58129-h-02-gettradeskewpriceimpactp-function-ignores-trade-contrac.sol);
[test/58129-h-02-gettradeskewpriceimpactp-function-ignores-trade-contrac_patch.sol](test/58129-h-02-gettradeskewpriceimpactp-function-ignores-trade-contrac_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_legacy_close_pays_half_skew` (control, original code) | PASS: v9 close charged -1e8, control 0, extra fill 1,000e18 DAI |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `half skew was not charged`; book fill 0, book holds 0 DAI; a direct v9 close returns 0 and the trader keeps 1,000 DAI |
| `test_patched_v10TradesStillPayHalfSkew` (functionality) | PASS: v10 close -1e8 and open +1e8, 1,000 DAI fill each |
| `test_patched_legacyIncreasePaysFullSkew` (functionality) | PASS: increasing a v9 trade is charged the full 2e8, a 2,000 DAI fill |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed book. "Go to the fix" stops on the version check that now sends the v9
close to the 0-impact branch.

## PoC

```bash
cd 58129-h-02-gettradeskewpriceimpactp-function-ignores-trade-contrac_exp
forge test -vv
```

`test_exploit_legacy_close_pays_half_skew` asserts the charged impact is -1e8, the control impact is 0, and the extra fill is 1,000e18 DAI.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58129-h-02-gettradeskewpriceimpactp-function-ignores-trade-contrac.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/GainsNetwork-security-review_2025-05-26.md
- gTrade contracts: https://github.com/GainsNetwork-org/gTrade-contracts

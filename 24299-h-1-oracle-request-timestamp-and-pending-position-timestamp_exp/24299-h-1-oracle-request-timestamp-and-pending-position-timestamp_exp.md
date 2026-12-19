# Perennial: a mismatched oracle timestamp makes a 1.000000 long impossible to close

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/dos/frozen-funds

> **Reproduction:** local synthetic, no fork. `PythOracle.request` is the audited body. The trader opens a long of 1.000000 (1,000,000 fixed-point units), posts 1,000 collateral, and the close is ignored. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/24299-h-1-oracle-request-timestamp-and-pending-position-timestamp.md -->
<!-- date: 2023-07 -->

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the close is ignored, so a 1.000000 long stays open and 1,000 collateral stays in the market |
| **Protocol** | Perennial V2 — `PythOracle.request` / `Market` pending positions |
| **Vulnerable code** | `versionList.push(block.timestamp)` while the position timestamp is `current()` |
| **Bug class** | Timestamp mismatch → position update ignored |
| **Finding** | Sherlock 2023-07 Perennial · #24299 · WATCHPUG, panprog |
| **Report** | [sherlock-audit/2023-07-perennial-judging](https://github.com/sherlock-audit/2023-07-perennial-judging/issues/42) |

## Root cause

`PythFactory.current()` rounds `block.timestamp` **up** to the next granularity boundary (`ceilDiv`). The market stamps the new pending position with that future timestamp, then calls `oracle.request` in the same update. `request` does not store `current()`. It stores `block.timestamp`:

```solidity
function request(address) external {
    if (versionList.length == 0 || versionList[versionList.length - 1] != block.timestamp) {
        // @> VULN: request key is block.timestamp, not current(), so the price misses the position
        versionList.push(block.timestamp);
    }
}
```

`commitRequested` writes the price at `versionList[i]`. Settlement then calls `oracle.at(position.timestamp)`. Those two keys differ whenever `block.timestamp` is not already on a boundary. With granularity 100 and `block.timestamp = 1`, the position is stamped **100** and the price is stored at **1**. The version is invalid, so the close is ignored.

## Attack path

```mermaid
flowchart TD
    A["Trader opens long 1.000000 and posts 1,000 collateral"] --> B["current rounds block.timestamp 1 up to 100"]
    B --> C["request pushes 1, not 100"]
    C --> D["Market records the long and holds the collateral"]
    D --> E["Keeper commits the price at timestamp 1"]
    E --> F["Trader submits a close"]
    F --> G["Settlement looks up timestamp 100, finds no price, ignores the close"]
    G --> H["Long stays 1.000000 and 1,000 collateral stays locked"]
```

## PoC

```bash
cd 24299-h-1-oracle-request-timestamp-and-pending-position-timestamp_exp
forge test -vv
```

The exploit asserts the long is still `1_000_000`, `closeIgnored` is true, and the market still holds `1_000 ether`. The control oracle pushes `current()` instead of `block.timestamp`. The same close is accepted: the long goes to 0 and the trader receives the 1,000 collateral back.

## Remediation

Stamp the request with `current()`, which is what the pending position already uses:

```solidity
function request(address) external {
    uint256 nextTimestamp = current();
    if (versionList.length == 0 || versionList[versionList.length - 1] < nextTimestamp) {
        versionList.push(nextTimestamp);
    }
}
```

Fixed in [equilibria-xyz/perennial-v2#57](https://github.com/equilibria-xyz/perennial-v2/pull/57).

## Fix

**Stamp oracle requests with `current()` instead of `block.timestamp`.** `PythOracle.request` reads `current()` into `currentTimestamp` and pushes that value, keeping the original `!=` duplicate check. That is the only change: the storage layout and the external interface stay as they are. This is the fix Perennial shipped ([perennial-v2#57](https://github.com/equilibria-xyz/perennial-v2/pull/57), commit `dbf04a0`).

```diff
     function request(address) external {
-        if (versionList.length == 0 || versionList[versionList.length - 1] != block.timestamp) {
-            // @> VULN: request key is block.timestamp, not current(), so the price misses the position
-            versionList.push(block.timestamp);
+        uint256 currentTimestamp = current();
+        if (versionList.length == 0 || versionList[versionList.length - 1] != currentTimestamp) {
+            versionList.push(currentTimestamp);
         }
     }
```

**Why it stops the exploit.** With granularity 100 and `block.timestamp` 1, the pending position is stamped 100. The request now stores 100 as well. `commitRequested` writes the price at 100, `oracle.at(100)` is valid, and the close is applied: the long goes to 0 and the trader receives the 1,000 collateral back. `run()` then fails `require(market.closeIgnored(), "close was applied")`. The whole run reverts, so no market is left holding the 1,000 collateral.

**Provenance.** Perennial's [PR 57](https://github.com/equilibria-xyz/perennial-v2/pull/57) (commit `dbf04a0`, "use correct current") substitutes `current()` for `block.timestamp` and keeps `!=`. The Sherlock recommendation, quoted in Remediation above, also changes the comparison to `<`. This patch follows the shipped `!=` body. `onlyAuthorized` stays omitted, as in the synthetic oracle: the market is the only caller, and a caller check would not fix the timestamp mismatch. `PythOracleFixed` in the original file is the control and is unchanged; it still uses the recommendation's `<` comparison. With this oracle's fixed granularity the two comparisons accept the same close.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/24299-h-1-oracle-request-timestamp-and-pending-position-timestamp.sol](patch/src/test/24299-h-1-oracle-request-timestamp-and-pending-position-timestamp.sol);
[test/24299-h-1-oracle-request-timestamp-and-pending-position-timestamp_patch.sol](test/24299-h-1-oracle-request-timestamp-and-pending-position-timestamp_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_close_ignored_collateral_locked` (control, original code) | PASS: long still 1,000,000, close ignored, market holds 1,000 ether, trader holds 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `close was applied`; the same open, commit, close and settle returns 1,000 ether to the trader, market holds 0, request key 100 |
| `test_patched_closeReturnsCollateral` (functionality) | PASS: same-block close returns 1,000 ether; at timestamp 101 the next request key is 200 and that close returns the second 1,000, trader holds 2,000 ether |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed oracle. "Go to the fix" stops on `currentTimestamp = current()`.

## References

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/24299-h-1-oracle-request-timestamp-and-pending-position-timestamp.md
- Judging issue: https://github.com/sherlock-audit/2023-07-perennial-judging/issues/42
- `PythOracle.request`: https://github.com/sherlock-audit/2023-07-perennial/blob/main/perennial-v2/packages/perennial-oracle/contracts/pyth/PythOracle.sol#L77-L81
- `PythFactory.current`: https://github.com/sherlock-audit/2023-07-perennial/blob/main/perennial-v2/packages/perennial-oracle/contracts/pyth/PythFactory.sol#L76

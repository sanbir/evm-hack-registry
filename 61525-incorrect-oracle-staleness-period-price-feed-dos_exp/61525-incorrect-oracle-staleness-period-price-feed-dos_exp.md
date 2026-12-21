# CAP Labs PriceOracle — global staleness period rejects valid feeds

> **Vulnerability classes:** vuln/oracle/stale-price · vuln/oracle/missing-validation · vuln/dos/frozen-funds
>
> **Reproduction:** local synthetic Foundry reduction; the complete passing trace is in [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61525-incorrect-oracle-staleness-period-leads-to-price-feed-dos-tr.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| Loss | A daily-heartbeat feed is rejected as stale, making dependent lending paths unavailable. |
| Vulnerable contract | `PriceOracle.getPrice` in [test/61525-incorrect-oracle-staleness-period-price-feed-dos.sol](test/61525-incorrect-oracle-staleness-period-price-feed-dos.sol) |
| Attacker EOA | `0x1111111111111111111111111111111111111111` |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.run()` |
| Chain · block · date | Ethereum model · block 0 · synthetic |
| Compiler | Solidity `^0.8.24` |
| Bug class | One global heartbeat/staleness threshold |

## TL;DR

CAP's oracle stores one staleness period for all assets. Configuring one hour for hourly ETH feeds makes a valid daily USDC-like report revert after five thousand seconds, causing a price-feed DoS.

## Background

Chainlink feeds publish at asset-specific heartbeats. A robust oracle stores each feed's heartbeat and validates freshness against that value, not a global constant.

## The vulnerable code

```solidity
function getPrice(address asset, uint256 nowTs) external view returns (uint256) {
    Feed memory f = feeds[asset];
    // @> VULN: every asset shares one staleness period; heartbeat is ignored.
    require(nowTs - f.updatedAt <= staleness, "stale price");
    return f.price;
}
```

## Root cause

The deployment sets `staleness = 1 hours` even though assets have 1-hour and 1-day heartbeats. The contract cannot distinguish a valid slow feed from a genuinely stale one.

## Preconditions

- At least two feeds have different update frequencies.
- The global staleness period is chosen for the faster feed.
- Lending/borrowing functions require `getPrice` to succeed.

## Attack walkthrough

1. Configure a daily-heartbeat feed with `updatedAt = 95,000`, `now = 100,000`.
2. The global one-hour check reverts even though the feed heartbeat allows it.
3. `staleFeedDos` and the heartbeat comparison prove the false rejection; see [output.txt:4](output.txt#L4).

## Diagrams

```mermaid
flowchart TD
    F[Daily feed: heartbeat 86400] --> O[Global staleness = 3600]
    O --> C{Age = 5000}
    C -->|global check| R[Revert: stale price]
    C -->|feed heartbeat| V[Would be valid]
```

## Remediation

Store a staleness/heartbeat value per feed and validate the Chainlink round's `updatedAt` against that value. Add configuration tests covering hourly and daily feeds, and define safe behavior when a feed is missing.

## Fix

**Check each feed against its own heartbeat.** `getPrice` compares the report age to `feeds[asset].heartbeat` instead of the single global `staleness`. Storage layout, `initialize`, `setFeed` and the `getPrice` interface stay the same. This is the per-asset staleness CAP Labs shipped ([PR #93](https://github.com/cap-labs-dev/cap-contracts/pull/93)): the live oracle stores `staleness[asset]`; this reduction already records each feed's heartbeat, so that value is the asset's period.

```diff
     function getPrice(address asset, uint256 nowTs) external view returns (uint256) {
         Feed memory f = feeds[asset];
-        // @> VULN: all assets share one staleness period, ignoring feed heartbeat.
-        require(nowTs - f.updatedAt <= staleness, "stale price");
+        // FIX: validate freshness against this feed's heartbeat (per-asset staleness).
+        require(nowTs - f.updatedAt <= f.heartbeat, "stale price");
         return f.price;
     }
```

**Why it stops the exploit.** `run()` still configures a daily feed (`heartbeat = 86400`, `updatedAt = 95000`) and reads it at `now = 100000`. Age 5000 is inside 86400, so `getPrice` returns `1000e8` instead of reverting with `stale price`. `staleFeedDos` is then false, and `require(staleFeedDos && heartbeatWouldAccept)` reverts with `oracle did not demonstrate false staleness`. A daily report older than 86400, or an hourly feed older than 3600, still reverts with `stale price`.

**Provenance.** Trail of Bits TOB-CAP-2 asked for asset-specific staleness. CAP Labs resolved it in [PR #93](https://github.com/cap-labs-dev/cap-contracts/pull/93) (commit `b5d0e3f`): `staleness` became `mapping(address => uint256)`, `setStaleness` takes an asset, and `_isStale` reads `staleness[_asset]`. This PoC never calls a per-asset setter, so the patch uses the heartbeat `setFeed` already stores. The shipped stale test is `age > staleness`; this model keeps its original `age <= period` check.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61525-incorrect-oracle-staleness-period-price-feed-dos.sol](patch/src/test/61525-incorrect-oracle-staleness-period-price-feed-dos.sol); [test/61525-incorrect-oracle-staleness-period-price-feed-dos_patch.sol](test/61525-incorrect-oracle-staleness-period-price-feed-dos_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_global_staleness_rejects_valid_slow_feed` (control, original code) | PASS: `getPrice` reverts with `stale price` at age 5000; heartbeat 86400 would accept |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `oracle did not demonstrate false staleness`; replayed `getPrice` returns `1000e8` |
| `test_patched_mixedHeartbeatsStillPriceAndRejectStale` (functionality) | PASS: daily feed priced at age 5000 and at 86400; daily age 86401 and hourly age 5000 still revert `stale price` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed oracle. "Go to the fix" stops on the `getPrice` call that now returns the daily feed's price.

## How to reproduce

```bash
cd evm-hack-registry/61525-incorrect-oracle-staleness-period-price-feed-dos_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding #61525](https://github.com/Auditware/AuditVault/blob/main/findings/61525-incorrect-oracle-staleness-period-leads-to-price-feed-dos-tr.md)
- [Trail of Bits CAP Labs review](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf)
- [Synthetic test](test/61525-incorrect-oracle-staleness-period-price-feed-dos.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf*

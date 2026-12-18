# API3 dAPI median can be moved by one compromised report

> **Vulnerability classes:** vuln/oracle/single-source · vuln/oracle/price-manipulation · vuln/oracle/missing-circuit-breaker
>
> **Reproduction:** the test signs three reports, submits them through the real API3 `BeaconUpdatesWithSignedData` path, and calls the real `DataFeedServer.updateBeaconSetWithBeacons` aggregation. With honest reports of 598 and 603, changing only the third report moves the returned median from 598 to 601. No downstream market is invented.

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/17624-compromise-of-a-single-oracle-enables-limited-control-of-the.md -->
<!-- date: 2022-03 -->

## Key info

| Field | Value |
|---|---|
| **Observed effect** | With two honest reports fixed at 598 and 603, one report can select any median inside that interval. |
| **Vulnerable implementation** | API3 `BeaconUpdatesWithSignedData` → `DataFeedServer.aggregateBeacons` → `Median.median` in [src/api3-server-v1](src/api3-server-v1). |
| **Harness** | `BeaconSetHarness` in the test adds only read/ID helpers to the exact API3 server base. |
| **Attack transaction** | `PoC_17624.test_one_compromised_oracle_moves_exact_dapi_median()` |
| **Chain / block / date** | Ethereum-compatible execution · local Foundry · 2022-03 report |
| **Compiler** | Solidity `0.8.17` (the vendored API3 source pragma) |
| **Bug class** | Median aggregation has no protection against a partially compromised oracle set. |

## TL;DR

For three values, the median is the middle ordered value. If two honest
oracles report 598 and 603, a compromised third oracle can report 598, 601,
603, or any value in between, and the exact API3 median follows it. A
downstream protocol that treats the dAPI result as an executable spot price
must add its own deviation, freshness, or circuit-breaker controls; this POC
deliberately stops at the real aggregation boundary instead of adding a
downstream protocol that is absent from the report.

## Source used by the test

The test uses the API3 `airnode-protocol-v1` source tree, including the real
signed-update and aggregation contracts:

- [BeaconUpdatesWithSignedData.sol](src/api3-server-v1/BeaconUpdatesWithSignedData.sol)
- [DataFeedServer.sol](src/api3-server-v1/DataFeedServer.sol)
- [Median.sol](src/api3-server-v1/aggregation/Median.sol)
- [QuickSelect.sol](src/api3-server-v1/aggregation/QuickSelect.sol)
- [Sort.sol](src/api3-server-v1/aggregation/Sort.sol)
- [ExtendedSelfMulticall.sol](src/utils/ExtendedSelfMulticall.sol)

The test-only `BeaconSetHarness` exposes the inherited data-feed read and ID
derivation helpers; all report authentication, storage updates, beacon-set
aggregation, sorting, and median selection execute from the vendored source.

## Vulnerable code path

The exact implementation sorts short arrays and returns the middle element:

```solidity
if (arrayLength <= MAX_SORT_LENGTH) {
    sort(array);
    if (arrayLength % 2 == 1) {
        return array[arrayLength / 2];
    }
}
```

`DataFeedServer.aggregateBeacons` reads each stored beacon, builds the value
array, and returns `int224(median(values))` for the beacon set. The signed
update entry point authenticates each Airnode report before writing that
stored value.

There is no quorum or deviation check in this aggregation operation. The
authentication and update plumbing around the server determines who may
submit each report, but once one report is controlled, the median itself
provides no further partial-compromise resistance.

## Reproduction walkthrough

1. Sign and submit real beacon updates for values 603, 598, and 598 through
   `updateBeaconWithSignedData`.
2. Call `updateBeaconSetWithBeacons`; the exact server stores median 598.
3. Sign one newer update for the compromised third Airnode with value 601 and
   aggregate the same beacon set again. The exact server now stores 601 while
   both honest reports remain unchanged.
4. The test asserts the exact three-unit shift and does not model a market,
   attacker balance, or profit number that is not present in the report.

## Impact and remediation

Any consumer that prices collateral, swaps, or liquidations directly from
this value can be operated at a value selected by one compromised source
within the honest range. API3's report recommends monitoring for suspicious
movement and making dAPI computations robust to partial compromise. Consumers
should additionally enforce source quorum, freshness, and maximum-deviation
checks appropriate to their risk.

## Attack sequence

```mermaid
sequenceDiagram
    actor Eve as Attacker (owns compromised Airnode O2 key)
    participant S as API3 BeaconUpdatesWithSignedData<br/>(real DataFeedServer + Median)
    Eve->>S: updateBeaconWithSignedData(O0, 603) [honest]
    Eve->>S: updateBeaconWithSignedData(O1, 598) [honest]
    Eve->>S: updateBeaconWithSignedData(O2, 598) [compromised]
    Eve->>S: updateBeaconSetWithBeacons([b0,b1,b2])
    S-->>Eve: median(603,598,598) = 598
    Eve->>S: updateBeaconWithSignedData(O2, 601) [only compromised report changes]
    Eve->>S: updateBeaconSetWithBeacons([b0,b1,b2])
    S-->>Eve: median(603,598,601) = 601
    Note over Eve,S: One source moved the dAPI median +3, to any point in [598,603]
```

## Fix

**Publish an odd-set median only when two beacons reported it.** `aggregateBeacons` still returns the median. On an odd-length beacon set it now reverts unless at least two beacons reported that median. Storage layout and the external interface are unchanged, and an even-length set still uses the original average.

```diff
         }
-        value = int224(median(values)); // @> VULN: one compromised report steers the aggregated dAPI value
+        value = int224(median(values));
+        // Odd-length median is one of the reports. One beacon must not be the
+        // only reporter of the value that gets published.
+        if (beaconCount % 2 == 1) {
+            uint256 medianSupport;
+            for (uint256 ind = 0; ind < beaconCount; ) {
+                if (values[ind] == int256(value)) {
+                    unchecked {
+                        medianSupport++;
+                    }
+                }
+                unchecked {
+                    ind++;
+                }
+            }
+            require(medianSupport >= 2, "Median lacks quorum");
+        }
         timestamp = uint32(uint256(median(timestamps)));
```

**Why it stops the exploit.** The first aggregation sorts 603, 598, 598. The middle value is 598, two beacons reported it, and the beacon set stores 598. The compromised Airnode then stores 601 on its own beacon. The second aggregation sorts 598, 601, 603 and the middle value is 601, with one reporter. `require(medianSupport >= 2)` reverts with `Median lacks quorum`, so the set stays 598 and the honest beacons stay 603 and 598. `Exploit.run()` reverts on that check.

**Provenance.** Trail of Bits finding 6 ([API3 assessment, 30 March 2022](https://github.com/trailofbits/publications/blob/master/reviews/API3.pdf)) says the short-term response is off-chain monitoring and the long-term response is a dAPI computation that tolerates a partial compromise. The report includes no patch, and it says a local check cannot fully remove this property of the median. API3 left `Median.median` as the middle report; the operational response was multi-provider beacon sets and repointing a dAPI away from a bad provider. This patch is the quorum part of the long-term recommendation, limited to odd-length sets. A spread or freshness bound accepts both the report's honest values (598, 598, 603) and the attack (598, 601, 603): the honest spread is wider, and the timestamps are one second apart. A compromised beacon that copies 603 makes the median 603, which two beacons then report, so that endpoint selection remains. An odd set of three distinct values reverts, because its median has one reporter. Even-length sets are the original code: `average(500, 700)` is still 600.

**Verified with Foundry.** The patched server is [patch/src/test/17624-compromise-of-a-single-oracle-enables-limited-control-of-the.sol](patch/src/test/17624-compromise-of-a-single-oracle-enables-limited-control-of-the.sol). [test/17624-compromise-of-a-single-oracle-enables-limited-control-of-the_patch.sol](test/17624-compromise-of-a-single-oracle-enables-limited-control-of-the_patch.sol) runs the same `Exploit` against it.

```bash
cd evm-hack-registry
_shared/run_poc.sh 17624-compromise-of-a-single-oracle-enables-limited-control-of-the_exp -vv
```

| Test | Result |
|---|---|
| `test_one_compromised_oracle_moves_exact_dapi_median` (control, original code) | PASS: beacon set stores 598, then 601 after the single updated report; shift of 3 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Median lacks quorum`; the same reports leave the beacon set at 598, the compromised beacon holds 601, and the honest beacons stay 603 and 598 |
| `test_patched_agreedUpdatesStillAggregate` (functionality) | PASS: two reports of 598 publish 598; both of those beacons moving to 610 publish 610; `average(500, 700)` is 600 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. **Go to the fix** highlights `require(medianSupport >= 2, "Median lacks quorum")` on the second aggregation, where 601 has a single reporter.

## How to reproduce

```bash
cd evm-hack-registry
_shared/run-poc/run_poc.sh 17624-compromise-of-a-single-oracle-enables-limited-control-of-the_exp -vvvvv
```

## Sources

- [AuditVault finding #17624](https://github.com/Auditware/AuditVault/blob/main/findings/17624-compromise-of-a-single-oracle-enables-limited-control-of-the.md)
- [Trail of Bits API3 Security Assessment (March 30, 2022)](https://github.com/trailofbits/publications/blob/master/reviews/API3.pdf)
- [API3 Airnode protocol source](https://github.com/api3dao/airnode-protocol-v1)
- [Real-source Forge test](test/17624-compromise-of-a-single-oracle-enables-limited-control-of-the_exp.sol)

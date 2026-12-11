# Switchboard — garbage collection drops the live oracle

> **Vulnerability classes:** vuln/oracle/stale-price

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/47982-incorrect-oracle-garbage-collection-ottersec-none-switchboar.md -->
<!-- date: 2023-06 -->

## Key info

| | |
|---|---|
| **Protocol** | Switchboard |
| **Finding** | OtterSec, AuditVault 47982 |
| **Vulnerable code** | `Oracle.oracleHeartbeat` → `OracleLib.setNumRows` |
| **Harm** | The price read returns 0. The trader is paid 0 instead of 2000e18. The book keeps 2000e18. |
| **Chain** | local synthetic |

## TL;DR

`oracleHeartbeat` garbage-collects an expired oracle, then calls `OracleLib.setNumRows(oracleId, 0)` on the live caller instead of `setNumRows(gcOracleId, 0)`. The live oracle stays in the queue with `numRows == 0`. The later read only accepts an oracle with `numRows == 1` and a fresh heartbeat, so it returns 0. Settlement pays 0. The fair price is 2000e18, so the trader is short 2000e18 and the book keeps that amount. The control zeroes the expired oracle, leaves the live `numRows` at 1, reads 2000e18, and pays 2000e18.

## The vulnerable code

```solidity
if ((OracleLib.oracles(gcOracleId).lastHeartbeat + queue.oracleTimeout) < block.timestamp) {
    emit OracleGC(gcOracleId, oracle.queueId);
    OracleLib.setNumRows(oracleId, 0);
    OracleQueueLib.swapRemove(oracle.queueId, gcIdx);
}
```

`setNumRows` is inlined by viaIR. The store that runs is:

```solidity
// @> VULN: heartbeat passes the live oracleId, so this store drops the fresh oracle
layout().oracles[id].numRows = n;
```

The fix is `OracleLib.setNumRows(gcOracleId, 0)`.

## Root cause

`numRows` is the count of queues an oracle belongs to. Other code assumes that count matches membership, and a read treats `numRows == 1` as "this oracle is the one live queue member." Garbage collection removes the expired oracle from the array, but it zeroes the heartbeat caller. The fresh oracle is dropped from the read. The expired oracle keeps `numRows == 1` after it has been removed.

## Preconditions

The queue is `[dead, live]` and `gcIdx` is 0. The dead oracle's `lastHeartbeat` is 0 and `oracleTimeout` is 0, so it is already expired at this block's timestamp. The live oracle's price is 2000e18 and its heartbeat is this block. The book holds 2000e18 of settlement tokens, which is the fair payout. No timestamp warp is required.

## Attack walkthrough

1. The dead oracle is enrolled at queue slot 0 with price 500e18 and `lastHeartbeat` 0.
2. The live oracle is enrolled with price 2000e18 and a heartbeat at `block.timestamp`.
3. 2000e18 settlement tokens are minted onto the book.
4. The live oracle calls `oracleHeartbeat`. The expiry check is true for the dead oracle.
5. `setNumRows` stores 0 on the live oracle. `swapRemove` deletes the dead oracle.
6. `latestPrice` skips the live oracle because `numRows` is 0 and returns 0.
7. `settle` sets `paid` to 0. The trader's balance stays 0. The book still holds 2000e18.

The control calls `setNumRows(gcOracleId, 0)`. The live oracle keeps `numRows == 1`, `latestPrice` returns 2000e18, and the trader receives 2000e18.

## Diagrams

```mermaid
flowchart TD
    A["Queue holds an expired oracle and a live oracle at 2000e18"] --> B["Live oracle calls oracleHeartbeat"]
    B --> C["VULN: setNumRows stores 0 on the live oracle"]
    C --> D["Expired oracle is removed and the live oracle is skipped"]
    D --> E["latestPrice returns 0"]
    E --> F["Trader is paid 0 and the book keeps 2000e18"]
```

## Impact

The trader who is owed the live price receives 0 instead of 2000e18. The book retains 2000e18. The same settlement on the fixed heartbeat pays the trader 2000e18 and leaves the book empty. The wrong amount is 2000e18.

## Remediation

Change `OracleLib.setNumRows(oracleId, 0)` to `OracleLib.setNumRows(gcOracleId, 0)` so garbage collection clears the expired oracle and the live oracle stays eligible.

## Fix

**Clear the expired oracle's numRows during garbage collection, not the live caller's.** In
`oracleHeartbeat` the garbage-collection branch passes `gcOracleId`, the expired oracle it is about
to swap-remove, to `OracleLib.setNumRows` instead of `oracleId`, the live caller. That argument is
the only code change; two adjacent comments are reworded. The storage layout and the interface are
unchanged.

```diff
             // swap remove queue.oracles[gcIdx]
-            // zeroes the live caller; the inlined store is the line marked @> VULN
-            OracleLib.setNumRows(oracleId, 0);
-            // FIX: OracleLib.setNumRows(gcOracleId, 0);
+            // zero the expired oracle being removed, not the live caller
+            OracleLib.setNumRows(gcOracleId, 0);
+            // the live caller keeps numRows == 1 and stays eligible for price reads
             OracleQueueLib.swapRemove(oracle.queueId, gcIdx);
```

**Why it stops the exploit.** The harm comes from the heartbeat zeroing the live oracle's
`numRows`, which makes `latestPrice` skip it and return 0. With the fix the store
(`layout().oracles[id].numRows = n`) clears the expired oracle in slot 0, which `swapRemove` takes
out of the queue. The live oracle keeps `numRows == 1`. The run's check that the live oracle was
dropped (`require(book.numRows(LIVE) == 0, "live dropped")`) reverts with `live dropped`, and the
whole run is rolled back: nothing is settled at a 0 price. Replaying the same steps against the
patched book, `latestPrice` returns 2000e18 and `settle` pays the trader the full 2000e18, leaving
the book with 0.

**Provenance.** OtterSec's remediation for this finding (OS-SWB-ADV-02 in the Switchboard EVM
review): change `setNumRows(oracleId, 0)` to `setNumRows(gcOracleId, 0)`. The report's Patch line
says Switchboard fixed it in commit `e833e48`. That commit is in Switchboard's EVM repository, which
is not public, so its exact diff could not be checked; the patch applies the one-argument change the
report gives.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/47982-incorrect-oracle-garbage-collection-ottersec-none-switchboar.sol](patch/src/test/47982-incorrect-oracle-garbage-collection-ottersec-none-switchboar.sol);
[test/47982-incorrect-oracle-garbage-collection-ottersec-none-switchboar_patch.sol](test/47982-incorrect-oracle-garbage-collection-ottersec-none-switchboar_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_read_is_zero_and_payout_short` (control, original code) | PASS: live `numRows` 0, read 0, trader paid 0, book keeps 2000e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `live dropped`; the same steps replayed leave live `numRows` 1 and dead `numRows` 0, read 2000e18, trader paid 2000e18, book 0 |
| `test_patched_heartbeatKeepsFreshOracles` (functionality) | PASS: when the GC target is fresh, nothing is removed, both oracles keep `numRows` 1, the read and settlement pay 1500e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `numRows` store, which now clears
the expired oracle while the live one keeps `numRows == 1`.

## How to reproduce

```bash
cd 47982-incorrect-oracle-garbage-collection-ottersec-none-switchboar_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/47982-incorrect-oracle-garbage-collection-ottersec-none-switchboar.md
- OtterSec report: https://switchboard.xyz/ (Switchboard EVM review, June 2023)
- Vulnerable function: `contracts/src/Switchboard/oracle/Oracle.sol` `oracleHeartbeat`, as quoted in the finding. Fixed in commit `e833e48`.

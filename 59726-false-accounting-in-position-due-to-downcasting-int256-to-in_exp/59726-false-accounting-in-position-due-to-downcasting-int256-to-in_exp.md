# Ithaca Ledger: an int64 downcast stores −2^63 instead of +2^63

> **Vulnerability classes:** vuln/arithmetic/int-downcast · vuln/logic/position-accounting

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/59726-false-accounting-in-position-due-to-downcasting-int256-to-in.md -->
<!-- date: 2023-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | The client's position is stored as **−9,223,372,036,854,775,808** (`int64.min`) instead of **+9,223,372,036,854,775,808** (`2^63`) |
| **Vulnerable contract** | `Ledger.processPositionUpdates` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-10 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Explicit `int256` → `int64` cast truncates |

## TL;DR

`processPositionUpdates` adds the new size in `int256`, then stores the sum with an `int64(...)` cast. The report's input is `4611686018427387904` (`2^62`). The first call fits. The second call sums to `2^63`, and the cast keeps the low 64 bits, which is `int64.min`. The published simplified `updatePositions` is external and has no caller check, so any address can write the client's position.

An `int256` ledger given the same two calls stores `+2^63`, which is not `int64.min`.

## The vulnerable code

```solidity
clientPositions[position.contractId][position.client] = int64(
    int256(clientPositions[position.contractId][position.client]) + int256(position.size)
); // @> VULN: downcast truncates 2^63 to int64.min
```

Solidity 0.8 checks arithmetic overflow. An explicit narrowing cast does not. It cuts off the high bits.

## Root cause

The position map is `int64`. The addition is widened to `int256` and then narrowed again. `2^63` is `0x8000000000000000`. As `int64` that bit pattern is `−2^63`, not `+2^63`.

## Preconditions

- The caller can reach `updatePositions`. In the published snippet that function is `external` and has no modifier.
- The same client and contract id are updated twice by `2^62`, or by any pair of sizes whose `int256` sum is outside `int64`.

## Attack walkthrough

1. Call `updatePositions` with size `2^62`. The stored position is `2^62`.
2. Call it again with size `2^62`.
3. The `int256` sum is `2^63`. The `int64` cast stores `−9223372036854775808`.
4. The sink is minted `2^63` of FALSE-POS, the magnitude of that false balance.

## Diagrams

```mermaid
flowchart TD
    A["updatePositions size = 2^62"] --> B["position is 2^62"]
    B --> C["second updatePositions size = 2^62"]
    C --> D["int256 sum is 2^63"]
    D --> E["int64 cast keeps the low 64 bits"]
    E --> F["stored position is int64.min"]
```

## Impact

The client's position balance is the sign-flipped minimum `int64` instead of a long of `2^63`. Anything that settles, margins, or pays from that stored position uses a balance that is off by `2^64`.

## Fix

**Store client positions as int256 and drop the int64 downcast.** `clientPositions` becomes an
`int256` mapping, and `processPositionUpdates` stores the `int256` sum as is. Nothing else in the
`Ledger` changes: `PositionParam.size` stays `int64`, and `updatePositions` keeps its signature.
This is the fix Ithaca shipped according to Quantstamp's report ("int256 across the project",
commit `ae69c23`).

```diff
-    mapping(uint32 => mapping(address => int64)) public clientPositions;
+    mapping(uint32 => mapping(address => int256)) public clientPositions; // FIX: positions are stored as int256
 ...
             position = positions[i];
-            clientPositions[position.contractId][position.client] = int64(int256(clientPositions[position.contractId][position.client]) + int256(position.size)); // @> VULN: downcast truncates 2^63 to int64.min
+            clientPositions[position.contractId][position.client] = clientPositions[position.contractId][position.client] + int256(position.size); // FIX: no int64 downcast, the int256 sum is stored as is
```

The public getter now returns `int256`, so the patched copy of `Exploit` types its two local reads
of it as `int256` (`mid`, `endPos`). Its calls and checks are unchanged.

**Why it stops the exploit.** The harm is the second write: `2^62 + 2^62 = 2^63` cut to the low
64 bits, `int64.min`. With the fix the mapping holds `+9223372036854775808`. The run's check that
the position wrapped (`require(endPos == type(int64).min, "wrapped")`) reverts with `wrapped`,
the whole run is rolled back, and no FALSE-POS is minted to the probe. Replaying the two updates
on the patched `Ledger` stores `+2^63`.

**Provenance.** Quantstamp's report marks the finding Fixed: the client used `int256` across the
project in commit `ae69c230605e4548746e843ac032e75d1f59fa97`. Ithaca's repository is not public,
so the commit itself could not be checked. Quantstamp's recommendation says the same: keep
everything `int256`. The patch applies it to the position store and leaves the `int64` input
type, which cannot overflow an `int256` sum. That matches the PoC's own `LedgerFixed` control.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/59726-false-accounting-in-position-due-to-downcasting-int256-to-in.sol](patch/src/test/59726-false-accounting-in-position-due-to-downcasting-int256-to-in.sol);
[test/59726-false-accounting-in-position-due-to-downcasting-int256-to-in_patch.sol](test/59726-false-accounting-in-position-due-to-downcasting-int256-to-in_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_run_positionBecomesInt64Min` (control, original code) | PASS: stored client position −9223372036854775808 (`int64.min`) |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `wrapped`, nothing minted; the same two updates store +9223372036854775808 |
| `test_patched_positionsNetCorrectly` (functionality) | PASS: a batch nets a long to 3e18 and books a 7e18 short; two `int64.min` shorts store −2^64 exactly |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Ledger. "Go to the fix" stops on the second write, where the sum
2^63 is stored without a downcast.

## How to reproduce

```bash
cd 59726-false-accounting-in-position-due-to-downcasting-int256-to-in_exp
forge test -vv
```

`test_run_positionBecomesInt64Min` calls `run()` and checks the stored position is `int64.min`. `test_control_int256KeepsPositiveSum` stores `+2^63` and asserts it is not `int64.min`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/59726-false-accounting-in-position-due-to-downcasting-int256-to-in.md
- Quantstamp Ithaca Finance: https://certificate.quantstamp.com/full/ithaca-finance/8cacdbf3-9f47-4135-854d-1d004abad065/index.html

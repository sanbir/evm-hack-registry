# EYWA — ProposalManager.CLOCK returns the block number

> **Vulnerability classes:** vuln/governance/timelock-bypass · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44336-incorrect-proposalmanagerclock-behaviour-mixbytes-none-eywa.md -->
<!-- date: 2024-11 -->

## Key info

| | |
|---|---|
| **Protocol** | EYWA DAO |
| **Finding** | MixBytes, November 2024, AuditVault 44336 |
| **Vulnerable code** | `ProposalManager.CLOCK` catch returns `block.number` |
| **Harm** | Snapshot is 172900 and the proposal is Defeated. The timestamp snapshot 1700172800 is still Pending. |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`ProposalManager` treats `EscrowManager` as the voting token and asks it for `CLOCK()`. The escrow has no such function. The call fails, and the catch returns `block.number`.

`votingDelay` is 2 days. On block 100 at timestamp 1700000000 the snapshot is `100 + 172800 = 172900`. The voting period is one week, so the deadline is 777700. That is already behind the current timestamp, and `state` is Defeated. A timestamp clock would snapshot at 1700172800 and the proposal would still be Pending.

## The vulnerable code

```solidity
try IClock(address(token)).CLOCK() returns (uint48 timepoint) {
    return timepoint;
} catch {
    // @> VULN: the catch returns block.number instead of block.timestamp.
    return uint48(block.number);
}
```

The report's fix is to return `block.timestamp` from that catch.

## Root cause

The Governor-style clock helper assumes that a token without `CLOCK()` is block-number mode. EYWA's escrow is timestamp mode and simply does not implement the function. The fallback therefore mixes a block number with a delay that was configured as 2 days of seconds. The vote window is placed in 1970 and is already closed.

## Preconditions

Block number 100. Timestamp 1700000000. Both are fixed for the whole transaction. `votingDelay` is 2 days and `votingPeriod` is 1 week. The token has no `CLOCK()`.

## Attack walkthrough

1. `propose` calls `CLOCK()`.
2. The escrow call reverts. The catch returns 100.
3. `proposalSnapshot` is 172900. `proposalDeadline` is 777700.
4. `state` is 2, Defeated, because the timestamp is past the deadline.
5. `fairSnapshot` is 1700172800. `fairState` is 0, Pending.

## Diagrams

```mermaid
flowchart TD
    A["propose calls CLOCK on the escrow"] --> B["Escrow has no CLOCK"]
    B --> C["VULN: catch returns block number 100"]
    C --> D["Snapshot is 172900"]
    D --> E["Deadline 777700 is already past"]
    E --> F["Proposal is Defeated, fair state is Pending"]
```

## Impact

A proposal created through this clock cannot be voted. Its snapshot and deadline are block-number-sized. The same proposal on a timestamp clock would not open for another 2 days.

## Remediation

Return `block.timestamp` from the catch, or implement `CLOCK()` on the escrow so the try succeeds.

## Fix

**Make ProposalManager's clock return block.timestamp.** `CLOCK()` no longer asks the escrow for a
`CLOCK()` it does not implement, so there is no catch that can fall back to `block.number`: it
returns `uint48(block.timestamp)`. This is what EYWA shipped: the re-audited
[ProposalManager deployed on Arbitrum](https://arbiscan.io/address/0xCd339e383CEa15a3762C2eb98B50F234f5a66B2b#code)
has `clock()` return `uint48(block.timestamp)` and `CLOCK_MODE()` return `"mode=timestamp"`. The
storage layout, the interface and the rest of the contract are unchanged.

```diff
     function CLOCK() public view returns (uint48) {
-        try IClock(address(token)).CLOCK() returns (uint48 timepoint) {
-            return timepoint;
-        } catch {
-            // @> VULN: the catch returns block.number instead of block.timestamp.
-            return uint48(block.number);
-        }
+        // FIX: the escrow token is timestamp-based and has no CLOCK(), so the
+        // governor's clock is block.timestamp itself, as in EYWA's deployed
+        // ProposalManager.clock(). There is no try/catch on the token any more,
+        // so nothing can fall back to block.number.
+        // (votingDelay and votingPeriod are seconds, matching this clock.)
+        return uint48(block.timestamp);
     }
```

**Why it stops the exploit.** The harm is a snapshot built from block number 100 plus a 2-day delay
in seconds: 172900, with a deadline of 777700 that is already behind the timestamp, so the
proposal is born Defeated. With the fix `propose()` snapshots at 1700000000 + 2 days = 1700172800,
the deadline is 1700777600, and `state` is 0 (Pending), the same as `fairState`. The run's check
for the buggy snapshot (`require(... == 172900, "snapshot is block.number + 2 days")`) reverts and
the run is rolled back.

**Provenance.** MixBytes recommended changing only the catch to return `block.timestamp`, and marks
the finding fixed in EYWA commit `39fba4b` (a private GitLab repository). The verified deployed
contract shows the shipped form: an unconditional timestamp clock with no `try`/`catch` on the
token. The patch follows that. The PoC's model has no `CLOCK_MODE()`, so that part is not modelled.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44336-incorrect-proposalmanagerclock-behaviour-mixbytes-none-eywa.sol](patch/src/test/44336-incorrect-proposalmanagerclock-behaviour-mixbytes-none-eywa.sol);
[test/44336-incorrect-proposalmanagerclock-behaviour-mixbytes-none-eywa_patch.sol](test/44336-incorrect-proposalmanagerclock-behaviour-mixbytes-none-eywa_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_clock_uses_block_number` (control, original code) | PASS: snapshot 172900, state 2 (Defeated); fair snapshot 1700172800, fair state 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `snapshot is block.number + 2 days`; the same `propose()` gives snapshot 1700172800, deadline 1700777600, state 0 (Pending) |
| `test_patched_proposalLifecycleFollowsTimestamps` (functionality) | PASS: Pending until the snapshot, Active from the snapshot through the deadline, closed after it; the clock ignores the block number |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops on the clock that now returns the
timestamp.

## How to reproduce

```bash
cd 44336-incorrect-proposalmanagerclock-behaviour-mixbytes-none-eywa_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44336-incorrect-proposalmanagerclock-behaviour-mixbytes-none-eywa.md
- MixBytes report: https://github.com/mixbytes/audits_public/blob/master/EYWA/DAO/README.md
- Audited commit `29465033f28c8d3f09cbc6722e08e44f443bd3b2`, `contracts/ProposalManager.sol`. Audit window started 14 Nov 2024.

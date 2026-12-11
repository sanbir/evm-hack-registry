# KittenSwap - split does not round the lock to the week

> **Vulnerability classes:** vuln/logic/rounding · vuln/governance/voting-power · vuln/arithmetic/slope

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` - no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/58158-h-07-inconsistent-rounding-of-lock-time-causes-voting-power_exp.sol](test/58158-h-07-inconsistent-rounding-of-lock-time-causes-voting-power_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58158-h-07-inconsistent-rounding-of-lock-time-causes-voting-power.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Loss** | The split lock claims **63072000 REWARD**. A week-aligned max lock of the same deposit is worth **62899199 REWARD**. Excess **172801 REWARD**. After both locks are expired the global slope is still **1 ether** |
| **Protocol** | KittenSwap VotingEscrow |
| **Vulnerable code** | `VotingEscrow.split` - `_locked.end = block.timestamp + MAXTIME` |
| **Bug class** | Unlock time is not rounded to the week, so the slope change is never applied |
| **Finding** | Pashov Audit Group - KittenSwap security review, 7 May 2025 · H-07 · id 58158 |
| **Report** | [KittenSwap-security-review_2025-05-07.md](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/58158-h-07-inconsistent-rounding-of-lock-time-causes-voting-power.md) |
| **Status** | Audit finding. Reproduced as a local synthetic. |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`create_lock` sets the unlock to `((block.timestamp + MAXTIME) / WEEK) * WEEK`. `split` sets it to `block.timestamp + MAXTIME` and does not round.

`MAXTIME` is 2 * 365 days (`63072000` seconds). `WEEK` is 7 days. At timestamp 1:

- rounded end = **62899200**, voting power = **62899199 ether**
- split end = **63072001**, voting power = **63072000 ether**

The checkpoint walks week boundaries and reads `slopeChanges` only there. The slope booked at **63072001** is never subtracted. After week 105 both locks are expired, and the global slope is still **1 ether**. The reward claim pays the split power: **63072000 REWARD**, which is **172801 REWARD** more than the week-aligned lock.

## The vulnerable code

```solidity
rawEnd = block.timestamp + MAXTIME; // @> VULN: split does not round the new end down to the week
L.end = rawEnd;
```

The checkpoint, from the same review:

```solidity
cursor += WEEK;
if (cursor > t) {
    cursor = t;
} else {
    d = slopeChanges[cursor]; // only a week timestamp is read
    lastSlopeDelta = d;
}
```

The fix is `_locked.end = ((block.timestamp + MAXTIME) / WEEK) * WEEK`.

## Root cause

Slope removal is scheduled at `locked.end`. The global walk only visits multiples of `WEEK`. An end that is not on that grid is never loaded, so that lock's slope stays in `globalSlope`, and the lock's own bias uses the longer end, so its voting power is larger than every other max lock.

## Preconditions

- The caller owns a lock and can split it.
- `block.timestamp + MAXTIME` is not already a multiple of `WEEK`. At timestamp 1 it is not.
- Rewards or votes read `votingPower`, which is `slope * (end - now)`.

## Attack walkthrough

1. Lock `63072000 ether` of LOCK with `create_lock`. End is **62899200**. Power is **62899199 ether**.
2. Lock the same amount and `split` all of it. The child end is **63072001**. Power is **63072000 ether**.
3. `slopeAt(105 weeks)` applies the honest slope change at **62899200** and skips **63072001**. Residual slope is **1 ether**.
4. `claim` pays **63072000 ether** of REWARD to the attacker.

Control: `split` rounds the end. Power stays **62899199 ether**. The same `slopeAt` returns **0**.

## Diagrams

```mermaid
flowchart TD
  A["create_lock rounds end to 62899200"] --> B["Power is 62899199"]
  C["split stores end 63072001"] --> D["Power is 63072000"]
  C --> E["slopeChanges at 63072001"]
  E --> F["Week walk never reads that slot"]
  F --> G["Global slope stays 1 ether"]
  D --> H["Claim pays 63072000 REWARD"]
```

## Impact

A splitter gets **172801 ether** more voting power than a max lock created the normal way, and is paid that power in rewards: **63072000 REWARD** instead of **62899199**. The global slope is still **1 ether** after both locks have expired, so later total-power decay is wrong as well.

## Remediation

Round the split end the same way as `create_lock`: `((block.timestamp + MAXTIME) / WEEK) * WEEK`.

## Fix

**Round the split lock's end down to the week, as create_lock does.** In `split`, the
children's end becomes `((block.timestamp + MAXTIME) / WEEK) * WEEK` instead of
`block.timestamp + MAXTIME`. That is the only change: the storage layout, the interface and
the checkpoint (`slopeAt`) are as before.

```diff
         _owner[_from] = address(0);
         _slope[_from] = 0;
 
-        rawEnd = block.timestamp + MAXTIME; // @> VULN: split does not round the new end down to the week
+        rawEnd = ((block.timestamp + MAXTIME) / WEEK) * WEEK; // FIX: round down to the week, as create_lock does
         L.end = rawEnd;
 
         L.amount = value - splitAmount;
```

**Why it stops the exploit.** The attack relies on the split child ending at **63072001**, off
the week grid: its power is **63072000 ether** and its slope change is booked on a slot the
checkpoint walk never reads. With the fix the child ends at **62899200**, the same week boundary
as `create_lock`, so its power is the fair **62899199 ether** and its slope is removed when that
week is reached (`slopeAt(105 weeks)` returns **0**). The run's check that the split end is the
unrounded 63072001 (`require(ve.rawEnd() == 63_072_001)`) reverts with `raw end`, the whole run is
rolled back, and the governor keeps all **63072000 REWARD**. Driving the same steps directly
against the patched escrow, the claim on the split NFT pays **62899199 REWARD**, the same as the
honest lock.

**Provenance.** Pashov Audit Group's recommendation for H-07: set
`_locked.end = ((block.timestamp + MAXTIME) / WEEK) * WEEK` in `split`. The report lists a
fixes-review commit in `Kittenswap/contracts`, but that repository is not public, and the live
veKITTEN implementation on HyperEVM is not source-verified, so the code KittenSwap shipped could
not be checked. The patch applies the recommendation verbatim on the PoC's `split` line.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58158-h-07-inconsistent-rounding-of-lock-time-causes-voting-power.sol](patch/src/test/58158-h-07-inconsistent-rounding-of-lock-time-causes-voting-power.sol);
[test/58158-h-07-inconsistent-rounding-of-lock-time-causes-voting-power_patch.sol](test/58158-h-07-inconsistent-rounding-of-lock-time-causes-voting-power_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_unrounded_split_inflates_power_and_slope` (control, original code) | PASS: split power 63072000 ether vs 62899199 fair, residual slope 1 ether, 63072000 REWARD claimed |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `raw end`; 0 REWARD claimed, governor keeps 63072000; the same steps give split power 62899199 ether, residual slope 0, claim pays 62899199 |
| `test_patched_partialSplitStaysOnWeekGrid` (functionality) | PASS: a 50/50 split keeps the amount and the power of the parent, both children end at 62899200, slope is 1 ether before that week and 0 after |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed escrow. "Go to the fix" stops on the `split` line that now rounds the
end down to the week.

## Sources

- [AuditVault finding 58158](https://github.com/Auditware/AuditVault/blob/main/findings/58158-h-07-inconsistent-rounding-of-lock-time-causes-voting-power.md)
- [Pashov KittenSwap review, 7 May 2025](https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md)

### Taxonomy

- `severity/high` · `sector/governance` · `sector/dex`
- `vuln/logic/rounding` · `vuln/governance/voting-power` · `vuln/arithmetic/slope`

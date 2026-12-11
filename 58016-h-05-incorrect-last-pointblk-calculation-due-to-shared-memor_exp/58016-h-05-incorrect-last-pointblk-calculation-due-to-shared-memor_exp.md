# KittenSwap: a shared point struct freezes the historical block

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/incorrect-state-transition · vuln/governance/proposal-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58016-h-05-incorrect-last-pointblk-calculation-due-to-shared-memor.md -->
<!-- date: 2025-05 -->

## Key info

| | |
|---|---|
| **Protocol** | KittenSwap VotingEscrow |
| **Finding** | Pashov H-05, AuditVault 58016 |
| **Vulnerable code** | `VotingEscrow._checkpoint` block extrapolation |
| **Harm** | The week point's block stays 800000. A vote read at block 850000 pays 604.8 ether. A fresh copy of the point records block 899999 and the same read pays 1209.6 ether. The reward is short 604.8 ether |
| **Chain** | local synthetic |

## TL;DR

`Point memory initial_last_point = last_point` does not copy a memory struct. It aliases it. The loop then sets `last_point.ts = t_i`, which also changes `initial_last_point.ts`. The next line adds `block_slope * (t_i - initial_last_point.ts) / MULTIPLIER` to the block, and that difference is 0, so `blk` stays 800000. The point one week later should be block 899999. A lookup at block 850000 therefore treats the decayed point as already reached and pays its bias, 604.8 ether, instead of the previous point's 1209.6 ether. Copying the four fields into a new `Point` advances the block and the lookup pays 1209.6 ether.

## The vulnerable code

```solidity
Point memory initial_last_point = last_point;
last_point.ts = t_i;
// @> VULN: initial_last_point aliases last_point, so (t_i - initial_last_point.ts) is 0
last_point.blk =
    initial_last_point.blk +
    (block_slope * (t_i - initial_last_point.ts)) / MULTIPLIER;
```

The fix builds a new `Point` from `bias`, `slope`, `ts`, and `blk` instead of assigning the memory struct.

## Root cause

In the compiler, a memory-to-memory struct assignment is a reference. `initial_last_point` and `last_point` are the same value. Any write through one is visible through the other, including the timestamp the block slope is measured from. The slope itself is non-zero: this block is 1000000 and the old point is block 800000, over two weeks. The product is still zero because the time input was overwritten.

## Preconditions

The replay block is number 1000000 at timestamp 1700697600, which is a week boundary. The previous point is two weeks earlier, block 800000, slope `1e15`, bias two weeks of that slope (1209.6 ether). The checkpoint steps one week and stores that point. The claim reads votes at block 850000. `run()` does not warp. The Foundry test rolls and warps once before `run()`, matching this single replay block.

## Attack walkthrough

1. The old point is stored at epoch 0: block 800000, bias 1209.6 ether.
2. `initial_last_point` aliases `last_point`.
3. `last_point.ts` becomes the week boundary. `initial_last_point.ts` moves with it.
4. The block update adds zero. `historicalBlk` is 800000.
5. Epoch 1 is stored with the decayed bias, 604.8 ether, and block 800000.
6. Block 850000 is `>=` both stored blocks, so the lookup returns epoch 1 and pays 604.8 ether.

The control copies the fields first. Epoch 1's block is 899999, which is still above 850000, so the lookup returns epoch 0 and the bias is 1209.6 ether.

## Diagrams

```mermaid
flowchart TD
    A["Old point is block 800000 with bias 1209.6 ether"] --> B["initial_last_point aliases last_point"]
    B --> C["VULN: timestamp write is visible through both names"]
    C --> D["Block delta is 0, so the week point stays at block 800000"]
    D --> E["Its bias has decayed to 604.8 ether"]
    E --> F["A read at block 850000 pays 604.8 ether"]
    F --> G["A fresh Point records block 899999 and the same read pays 1209.6 ether"]
```

## Impact

The voter is paid 604.8 ether. The vote weight a correct block extrapolation would still attach to block 850000 is 1209.6 ether. The reward is short 604.8 ether, one week of slope. Any historical balance that binary-searches these blocks picks the wrong epoch.

## Fix

**Copy last_point into a fresh Point before the week loop.** `initial_last_point` is built as a
new `Point` from `last_point`'s `bias`, `slope`, `ts` and `blk` instead of being assigned
the same memory struct. The only other change rewords the `VULN` comment; the storage layout,
the interface and the rest of `_checkpoint` are as before.

```diff
-        Point memory initial_last_point = last_point;
+        Point memory initial_last_point = Point({bias: last_point.bias, slope: last_point.slope, ts: last_point.ts, blk: last_point.blk}); // FIX: a fresh copy, not an alias
         uint256 t_i = (lastTs / WEEK) * WEEK;
         uint256 last_checkpoint = lastTs;
         t_i += WEEK;
         last_point.bias -= last_point.slope * int128(int256(t_i - last_checkpoint));
         last_checkpoint = t_i;
         last_point.ts = t_i;
-        // @> VULN: initial_last_point aliases last_point, so (t_i - initial_last_point.ts) is 0
+        // initial_last_point is a separate copy, so (t_i - initial_last_point.ts) is one week
         last_point.blk = initial_last_point.blk + (block_slope * (t_i - initial_last_point.ts)) / MULTIPLIER;
```

**Why it stops the exploit.** The bug needs `last_point.ts = t_i` to also overwrite
`initial_last_point.ts`, which makes the block delta 0. With a separate copy the delta is one
week, so the week point records block 899999 instead of 800000. Block 850000 is below it, so the
lookup returns the old point's full 1209.6 ether bias rather than the decayed 604.8. The run
funds the escrow with only the 604.8 ether the buggy read pays, so the claim's transfer reverts
with `bal` and the whole run is rolled back: the voter is never paid the decayed bias. Funded
with 1209.6 ether, the same patched escrow pays the full 1209.6 ether and records block 899999.

**Provenance.** Pashov's H-05 recommendation: build `initial_last_point` as
`Point({bias, slope, ts, blk})` from `last_point`. The report names a fixes-review commit in
`Kittenswap/contracts`, but that repository is not public, and the live veKITTEN implementation
on HyperEVM is not verified, so the shipped code could not be checked. The patch writes the copy
on one line so the PoC's other line numbers do not shift.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58016-h-05-incorrect-last-pointblk-calculation-due-to-shared-memor.sol](patch/src/test/58016-h-05-incorrect-last-pointblk-calculation-due-to-shared-memor.sol);
[test/58016-h-05-incorrect-last-pointblk-calculation-due-to-shared-memor_patch.sol](test/58016-h-05-incorrect-last-pointblk-calculation-due-to-shared-memor_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_historicalBlockStaysAndRewardIsLow` (control, original code) | PASS: `historicalBlk` 800000, paid 604.8 ether, short 604.8 ether |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `bal`; voter holds 0, nothing stored; funded with 1209.6 ether the escrow records block 899999 and pays 1209.6 ether |
| `test_patched_checkpointExtrapolatesBlock` (functionality) | PASS: week point block 899999 with bias 604.8 ether, same block and votes as the PoC's `VotingEscrowFixed`; with half the blocks the week point is 849999 and the read at 850000 correctly pays 604.8 ether |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed escrow. "Go to the fix" stops on the line that now copies the old point.

## How to reproduce

```bash
cd 58016-h-05-incorrect-last-pointblk-calculation-due-to-shared-memor_exp
forge test -vv
```

`run()` does not warp. The control test records block 899999 and returns the full bias.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/58016-h-05-incorrect-last-pointblk-calculation-due-to-shared-memor.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/KittenSwap-security-review_2025-05-07.md
- Same function is also filed as AuditVault 58156. This reproduction is 58016 only.

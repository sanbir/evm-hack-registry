# RipIt: When the first prizeId is selected

> **Vulnerability classes:** vuln/locked-funds
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62544-h-07-spinlottery-will-break-if-the-first-prizeid-is-selected.md -->

## Root cause

When the first prizeId is selected, _claimPrize does both firstPrizeId++ and nextPrizeId--, collapsing a 2-prize window to 0 after one claim; the moved survivor and its escrowed NFT are permanently stranded (next spin reverts NoPrizesAvailable), vs the fixed variant which claims both prizes.

```solidity
        }

        // If we've removed the first prize, increment firstPrizeId
        if (prizeId == pool.firstPrizeId) {
            pool.firstPrizeId++; // @> BUG: with nextPrizeId-- below, the window shrinks by 2 not 1; the moved survivor at the freed slot falls below firstPrizeId and is stranded forever
        }
```

## Why it's exploitable here

When the first prizeId is selected, _claimPrize does both firstPrizeId++ and nextPrizeId--, collapsing a 2-prize window to 0 after one claim; the moved survivor and its escrowed NFT are permanently stranded (next spin reverts NoPrizesAvailable), vs the fixed variant which claims both prizes.

## Attack path

```mermaid
flowchart TD
  S0["Decode a packed prize slot"]
  S1["Read the prize window pointers"]
  S2["Count claimable prizes"]
  S3["Enter the claim routine"]
  S4["Selected prize isn't the tail"]
  H["When the first prizeId is selected, _claimPrize does both firstPrizeId"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x671d353a77…`:

1. **L80** — Decode a packed prize slot: Helper `unpackPrize` decodes a packed slot into its NFT address, `tokenId`, and rarity — the accessor the claim path relies on.
2. **L97** — Read the prize window pointers: `getPointers` exposes a rarity's `first` and `next` pointers — the two indices whose gap defines how many prizes remain claimable.
3. **L106** — Count claimable prizes: `claimableCount` reports how many prizes sit between the first and next pointers in a rarity's window.
4. **L122** — Enter the claim routine: `_claimPrize` selects a prize by random value and advances the window pointers to consume it.
5. **L136** — Selected prize isn't the tail: Branch taken when the chosen `prizeId` is not the last slot, moving the tail survivor into the freed position.
6. **L145** — First-slot claim shrinks window twice: Root-cause bug: when `prizeId == firstPrizeId` the code both increments `firstPrizeId` and decrements `nextPrizeId`, collapsing a 2-prize window to 0.
7. **L153** — Unpack the won NFT: Unpacks the selected slot's packed value into the NFT address and `tokenId` to hand to the winner.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62544-h-07-spinlottery-will-break-if-the-first-prizeid-is-selected_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **When the first prizeId is selected, _claimPrize does both firstPrizeId++ and nextPrizeId--, collapsing a 2-prize window to 0 after one claim**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Stop moving firstPrizeId when the first prize is drawn.** `_claimPrize` loses the
`if (prizeId == pool.firstPrizeId) { pool.firstPrizeId++; }` block. That is the only change: the
storage layout, the interface and the unordered-removal step are as before.

```diff
             delete pool.prizeData[prizeId];
         }
 
-        // If we've removed the first prize, increment firstPrizeId
-        if (prizeId == pool.firstPrizeId) {
-            pool.firstPrizeId++; // @> BUG: with nextPrizeId-- below, the window shrinks by 2 not 1; the moved survivor at the freed slot falls below firstPrizeId and is stranded forever
-        }
+        // FIX: no firstPrizeId++ here. The freed slot now holds the last prize (or was the
+        // last slot), so the window only shrinks from the top: firstPrizeId stays where it is.
 
         // Decrement nextPrizeId
         pool.nextPrizeId--;
```

**Why it stops the exploit.** The run seeds two prizes in the window [1, 3) and spins with
`randomValue` 0, which draws `prizeId` 1, the first prize. The last prize (token 200) is moved into
slot 1 as before, but now only `nextPrizeId` moves (3 to 2), so the window [1, 2) still holds it.
`claimableCount` returns 1 instead of 0 and the second spin delivers token 200 to the second
winner. The run's check that the window collapsed to 0 (`require(claimableAfterBuggy == 0)`)
reverts with `window must collapse 2 -> 0`, the whole run is rolled back and the sink holds
0 LOCKED-PRIZE.

**Provenance.** Pashov Audit Group's recommendation in the
[RipIt security review](https://github.com/pashov/audits/blob/master/team/md/RipIt-security-review_2025-04-25.md)
(H-07): remove the `pool.firstPrizeId++` logic, because the last prize is moved to the first
position. The report marks the finding Resolved at fixes-review commit `2c22ac3` of
`ripdotfun/rip-it-core`, but that repository is not public, so the shipped code could not be read.
The patch removes the `if` block and leaves a two-line comment in its place.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62544-h-07-spinlottery-will-break-if-the-first-prizeid-is-selected.sol](patch/src/test/62544-h-07-spinlottery-will-break-if-the-first-prizeid-is-selected.sol);
[test/62544-h-07-spinlottery-will-break-if-the-first-prizeid-is-selected_patch.sol](test/62544-h-07-spinlottery-will-break-if-the-first-prizeid-is-selected_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_firstPrizeSelected_strandsSurvivor` (control, original code) | PASS: window 2 to 0 after one claim, pointers (2, 2), second spin reverts `NoPrizesAvailable`, token 200 locked in the lottery, 1 LOCKED-PRIZE marked |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `window must collapse 2 -> 0`; on the same state the pointers go to (1, 2), 1 prize stays claimable and the second spin delivers token 200 |
| `test_patched_drawsEveryPrizeOnce` (functionality) | PASS: 5 prizes drawn at first, middle and last indexes; each claim shrinks the window by one, `firstPrizeId` never moves, every NFT reaches its winner, then `NoPrizesAvailable` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed lottery. "Go to the fix" stops on `pool.nextPrizeId--`, now the only
pointer that moves when the first prize is drawn.

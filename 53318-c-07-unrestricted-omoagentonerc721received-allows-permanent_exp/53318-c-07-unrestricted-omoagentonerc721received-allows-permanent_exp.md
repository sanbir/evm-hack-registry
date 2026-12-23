# Omo: unrestricted onERC721Received locks 1000

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/access-control/missing-auth

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53318-c-07-unrestricted-omoagentonerc721received-allows-permanent.md -->
<!-- date: 2025-01 -->

## Key info

| | |
|---|---|
| **Protocol** | Omo |
| **Finding** | Pashov Audit Group C-07, AuditVault 53318 |
| **Vulnerable code** | `OmoAgent.onERC721Received` |
| **Harm** | A fake position id makes topOffToAgent revert, so 1000 of backing stays in the agent. The fixed hook does not track the id and pays the 1000. |
| **Chain** | local synthetic |

## TL;DR

`depositPosition` moves the NFT with `transferFrom`, so `onERC721Received` is not part of a real deposit. The hook still has no caller check. An attacker adds token id 2. `topOffToAgent` reverts on that id and the 1000 already deposited cannot leave.

## The vulnerable code

```solidity
            // @> VULN: any caller adds tokenId; depositPosition uses transferFrom so this hook never runs on a real deposit
            _addPositionId(tokenId);
```

## Root cause

The hook writes `_positionIds` for any caller. A later loop requires every id to have a nonzero value.

## Preconditions

The agent already holds position 1 backed by 1000. The attacker can call the hook directly.

## Attack walkthrough

1. Deposit position 1 with 1000 of backing. See [output.txt](output.txt).
2. Call `onERC721Received` with token id 2.
3. `_addPositionId` stores id 2.
4. `positionCount` is 2.
5. `topOffToAgent` reverts on the unknown id.
6. The agent balance is still 1000. The fixed hook leaves the count at 1 and pays the 1000.

## Diagrams

```mermaid
flowchart TD
    A["Deposit position 1 with 1000"] --> B["Hook stores fake id 2"]
    B["Hook stores fake id 2"] --> C["topOff walks both ids"]
    C["topOff walks both ids"] --> D["Unknown id reverts"]
    D["Unknown id reverts"] --> E["1000 stays in the agent"]
```

## Impact

The owner's 1000 cannot be withdrawn. The fixed hook returns the selector and does not record the id, so topOff pays 1000.

## Remediation

Do not call `_addPositionId` from `onERC721Received`. The deposit path already records the id.

## Fix

**Stop tracking token ids in onERC721Received.** The hook no longer calls `_addPositionId`.
`depositPosition` still records the id after `transferFrom`. The hook still returns the ERC-721
receiver selector, and the storage layout is unchanged: the PoC-only `trackOnReceive` flag stays
in its slot. This is the change Pashov C-07 recommended
([Omo security review](https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md)).

```diff
         if (trackOnReceive) {
-            // @> VULN: any caller adds tokenId; depositPosition uses transferFrom so this hook never runs on a real deposit
-            _addPositionId(tokenId);
+            // FIX: do not add tokenId; depositPosition already records the id
+            // the hook still returns the ERC-721 receiver selector
         }
```

**Why it stops the exploit.** The attack deposits position 1 with 1000 of backing, then calls
`onERC721Received` with token id 2. On the original agent that call pushed id 2 into
`_positionIds`, `topOffToAgent` later reverted on the unknown id, and the 1000 stayed in the
agent. With the fix the hook returns without writing, `positionCount` stays 1, and the PoC's
`require(positionCount == 2, "fake tracked")` reverts. The whole run rolls back. An honest
deposit of position 1 still records the id, a later hook call with id 2 still leaves the count
at 1, and `topOffToAgent` pays the 1000 to the owner.

**Provenance.** Pashov C-07 recommends removing the tracking call from
`OmoAgent.onERC721Received` because `depositPosition` already adds the NFT position. The
[PDF report](https://github.com/pashov/audits/blob/master/team/pdf/Omo-security-review_2025-01-25.pdf)
marks C-07 Resolved at fixes-review commit `d2e1c2fb65d30591b41fd83771218f1445d1a8ef` of
`omo-protocol/omo-mvp`, but that repository is not public, so the shipped source could not be
inspected. The patch applies the finding's recommendation to this PoC. The commented
`positionManager` check is left commented; the finding asked to stop tracking in the hook, not
to restore a caller check.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/53318-c-07-unrestricted-omoagentonerc721received-allows-permanent.sol](patch/src/test/53318-c-07-unrestricted-omoagentonerc721received-allows-permanent.sol);
[test/53318-c-07-unrestricted-omoagentonerc721received-allows-permanent_patch.sol](test/53318-c-07-unrestricted-omoagentonerc721received-allows-permanent_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_fake_position_id_bricks_topoff_and_locks_1000` (control, original code) | PASS: fake id 2 is tracked, `topOffToAgent` reverts, 1000 stays in the agent |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `fake tracked`; after the rollback `positionCount` is 0 and the agent holds 0 |
| `test_patched_depositAndTopOffStillWork` (functionality) | PASS: deposit records position 1, a hook call with id 2 leaves the count at 1, `topOffToAgent` pays 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed agent. "Go to the fix" stops in `OmoAgent.positionCount` after
the hook call with token id 2: the count is still 1, so the run's `fake tracked` check fails.

## How to reproduce

```bash
cd 53318-c-07-unrestricted-omoagentonerc721received-allows-permanent_exp
forge test -vv
```

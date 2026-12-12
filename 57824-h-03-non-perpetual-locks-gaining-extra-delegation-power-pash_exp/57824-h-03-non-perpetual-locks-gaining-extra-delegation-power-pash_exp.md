# Hyperstable: Non-perpetual locks gain extra delegation power

> **Vulnerability classes:** vuln/logic · vuln/governance · vuln/accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable delegation code (`vePeg._delegate` / `_moveAllDelegates`) is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/Hyperstable-security-review_2025-03-19.md -->

## Root cause

`vePeg._delegate(_from, _to)` gates delegation on the *source* token `_from` being perpetually locked, intending that only perpetual locks carry delegation power. But delegation is then applied at the **address** level: `_moveAllDelegates` copies **every** tokenId the owner holds — including non-perpetual locks — into the delegatee's checkpoint, so passing one perpetual lock through the gate leaks the voting power of all the owner's non-perpetual locks. The vulnerable lines, reproduced verbatim from the finding:

```solidity
//File: src/governance/vePeg.sol

function _moveAllDelegates(address owner, address srcRep, address dstRep) internal {
    --- SNIPPED 
---

    if (dstRep != address(0)) {
        --- SNIPPED 
---

        // Plus all that's owned
        for (uint256 i = 0; i < ownerTokenCount; i++) {
@>          uint256 tId = ownerToNFTokenIdList[owner][i];   //@audit This contains all locks, including non-perpetual locks
            dstRepNew.push(tId);
        }

        --- SNIPPED 
---
    }
}
```

The `require(currentLock.perpetuallyLocked == true, ...)` check in `_delegate` only validates the single `_from` lock. `_moveAllDelegates` then ignores that restriction entirely and iterates `ownerToNFTokenIdList[owner]`, which lists all of the owner's locks regardless of their `perpetuallyLocked` flag.

## Why it's exploitable here

Following the finding's mechanism with concrete numbers:

1. The owner holds three self-owned locks: one **perpetual** lock of `100e18` (tokenId 1) and **two non-perpetual** locks of `50e18` each (tokenIds 2 and 3).
2. The owner calls `delegate(perpId, toId)`. Because `perpId` is the perpetual lock, the `perpetuallyLocked == true` gate passes.
3. `_moveAllDelegates` copies **all three** of the owner's tokenIds into the delegatee's checkpoint — not just the perpetual one.
4. `getVotes(delegatee)` now returns `200e18`, but only `100e18` should have been delegated. The extra `100e18` comes from the two non-perpetual locks that are supposed to carry **no** delegation power — inflating the delegatee's governance weight.

## Attack path

```mermaid
flowchart TD
  S0["Owner holds mixed locks"]
  S1["Votes sum checkpoint locks"]
  S2["Perpetual-only delegation gate"]
  S3["Select checkpoint slot"]
  S4["Strip old delegate's tokens"]
  H["Delegatee gains 100e18 of leaked non-perpetual power"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `vePeg…`:

1. **L74** — Owner holds mixed locks: Setup: ownerToNFTokenIdList records every lock an owner holds — perpetual and non-perpetual alike — indexed by position.
2. **L106** — Votes sum checkpoint locks: getVotes tallies delegation power by summing the balance of every tokenId in the account's latest delegation checkpoint.
3. **L126** — Perpetual-only delegation gate: _delegate proceeds only when the source lock _from is perpetually locked, meant to ensure only perpetual locks confer delegation power.
4. **L140** — Select checkpoint slot: _findWhatCheckpointToWrite picks the delegatee's next checkpoint index so the new delegation snapshot can be recorded.
5. **L154** — Strip old delegate's tokens: For a non-zero previous delegate, the loop rebuilds its checkpoint without any tokenId the owner holds, clearing prior delegation.
6. **L182** — Carry over delegatee's tokens: The delegatee's existing checkpoint tokenIds are copied forward unchanged before the owner's locks get appended.
7. **L186** — All owned locks copied in: Root cause: the loop copies every tokenId in ownerToNFTokenIdList into the delegatee, adding the owner's non-perpetual locks despite the perpetual-only gate.
8. **L204** — Leaked power booked to SINK: The 100e18 of delegation power leaked from two non-perpetual locks is recorded to SINK, quantifying voting power the delegatee should never hold.

## Fix

**Remove delegation from vePeg.** The patched `vePeg` has no `delegate()` entry point, no
`_delegate`, no `_moveAllDelegates` and no `_findWhatCheckpointToWrite` (a helper only those
functions used). Storage layout, lock creation and the `getVotes` / `delegates` views are
unchanged. This is the fix Hyperstable shipped for the same bug: commit `7466285`, "completely
removing delegation", as recorded in the remediation notes of
[0x52's review of the same code](https://github.com/IAm0x52/audit-portfolio/blob/main/reports/25-03-20-hyperstable.md).

```diff
         return _delegates[account];
     }
 
-    /// @notice Public entrypoint used by the exploit. Auth (owner/approval of
-    ///         `_from`) is not the vulnerable concern and is omitted.
-    function delegate(uint256 _from, uint256 _to) external {
-        _delegate(_from, _to);
-    }
-
-    // ── VERBATIM audited source (embedded finding snippet) ──
-    function _delegate(uint256 _from, uint256 _to) internal {
-        LockedBalance memory currentLock = locked[_from];
-        require(currentLock.perpetuallyLocked == true, "Lock is not perpetual");
-        // --- SNIPPED (faithfully reconstructed): resolve delegator / delegatee
-        //     at the ADDRESS level and record the new address-level delegate ---
-        address delegator = idToOwner[_from];
-        address currentDelegate = delegates(delegator);
-        address delegatee = idToOwner[_to];
-        _delegates[delegator] = delegatee;
-        emit DelegateChanged(delegator, currentDelegate, delegatee);
-
-        _moveAllDelegates(delegator, currentDelegate, delegatee);
-    }
-
-    function _findWhatCheckpointToWrite(address account) internal view returns (uint32) {
-        uint256 _timestamp = block.timestamp;
-        uint32 _nCheckPoints = numCheckpoints[account];
-        if (_nCheckPoints > 0 && checkpoints[account][_nCheckPoints - 1].timestamp == _timestamp) {
-            return _nCheckPoints - 1;
-        } else {
-            return _nCheckPoints;
-        }
-    }
-
-    // ── VERBATIM audited source (embedded finding snippet) ──
-    function _moveAllDelegates(address owner, address srcRep, address dstRep) internal {
-        // You can only redelegate what you own
-        if (srcRep != dstRep) {
-            if (srcRep != address(0)) {
-                uint32 srcRepNum = numCheckpoints[srcRep];
-                uint256[] storage srcRepOld =
-                    srcRepNum > 0 ? checkpoints[srcRep][srcRepNum - 1].tokenIds : checkpoints[srcRep][0].tokenIds;
-                uint32 nextSrcRepNum = _findWhatCheckpointToWrite(srcRep);
-                uint256[] storage srcRepNew = checkpoints[srcRep][nextSrcRepNum].tokenIds;
-                // All the same except what owner owns
-                for (uint256 i = 0; i < srcRepOld.length; i++) {
-                    uint256 tId = srcRepOld[i];
-                    if (idToOwner[tId] != owner) {
-                        srcRepNew.push(tId);
-                    }
-                }
-
-                numCheckpoints[srcRep] = srcRepNum + 1;
-            }
-
-            if (dstRep != address(0)) {
-                uint32 dstRepNum = numCheckpoints[dstRep];
-                uint256[] storage dstRepOld =
-                    dstRepNum > 0 ? checkpoints[dstRep][dstRepNum - 1].tokenIds : checkpoints[dstRep][0].tokenIds;
-                uint32 nextDstRepNum = _findWhatCheckpointToWrite(dstRep);
-                uint256[] storage dstRepNew = checkpoints[dstRep][nextDstRepNum].tokenIds;
-                uint256 ownerTokenCount = ownerToNFTokenCount[owner];
-                require(dstRepOld.length + ownerTokenCount <= MAX_DELEGATES, "dstRep would have too many tokenIds");
-                // All the same
-                for (uint256 i = 0; i < dstRepOld.length; i++) {
-                    uint256 tId = dstRepOld[i];
-                    dstRepNew.push(tId);
-                }
-                // Plus all that's owned
-                for (uint256 i = 0; i < ownerTokenCount; i++) {
-                    uint256 tId = ownerToNFTokenIdList[owner][i]; // @> VULN: copies ALL owned locks (perpetual AND non-perpetual) into the delegatee, despite _delegate only gating the single `_from` lock on perpetuallyLocked
-                    dstRepNew.push(tId);
-                }
-
-                numCheckpoints[dstRep] = dstRepNum + 1;
-            }
-        }
-    }
+    // FIX: delegation is removed: no `delegate()` entry point, no `_delegate` and no
+    // `_moveAllDelegates`, so no lock (perpetual or not) can move its power to another account.
 }
```

The PoC's `Exploit` still sends the same calldata. Its call to the removed function now goes through
a one-function interface declared at the end of the file, a type-only change:

```diff
         // delegate through the perpetual `_from` gate (perpId is perpetual -> passes)
-        vuln.delegate(perpId, toId);
+        IvePegDelegation(address(vuln)).delegate(perpId, toId);
```

```diff
 }
+
+// The pre-fix public entry point. The attacker keeps sending the same calldata (same
+// selector and arguments) as in the vulnerable run; the patched vePeg no longer has it.
+interface IvePegDelegation {
+    function delegate(uint256 _from, uint256 _to) external;
+}
```

**Why it stops the exploit.** The attack depends on one call, `delegate(perpId, toId)`, where the
perpetual lock passes the `perpetuallyLocked` check and `_moveAllDelegates` then copies all three
of the owner's locks into the delegatee's checkpoint. In the patched contract no function matches
the `delegate(uint256,uint256)` selector and there is no fallback, so the call reverts with empty
data and `run()` reverts with it. The delegatee's `getVotes` stays 0 instead of 200e18, no
delegation checkpoint is written, and none of the 100e18 of non-perpetual lock power (two 50e18
locks) moves to anyone.

**Provenance.** Pashov's report (review commit `4f65012`) recommended either delegating a single
token through `_moveTokenDelegates` with a delegatee-address interface, or making address-level
delegation explicit in the interface. 0x52 reviewed the same commit, `4f65012`, reported the same
bug as M-03 ("vePeg#_delegate perpetualLocked requirement can easily be bypassed"), and lists the
remediation as commit `7466285`, which removes delegation completely. hyperstable/contracts is not
public (GitHub returns 404), so the commit could not be read. The patch applies that described change to the PoC's
`vePeg` double by deleting the delegation code. It does not follow Pashov's single-token suggestion.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57824-h-03-non-perpetual-locks-gaining-extra-delegation-power-pash.sol](patch/src/test/57824-h-03-non-perpetual-locks-gaining-extra-delegation-power-pash.sol);
[test/57824-h-03-non-perpetual-locks-gaining-extra-delegation-power-pash_patch.sol](test/57824-h-03-non-perpetual-locks-gaining-extra-delegation-power-pash_patch.sol)
runs the same `Exploit` against it.

```bash
cd 57824-h-03-non-perpetual-locks-gaining-extra-delegation-power-pash_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_nonPerpetualLocksLeakDelegationPower` (control, original code) | PASS: delegatee gets 200e18, 100e18 of it from non-perpetual locks; 100e18 veLEAK minted to SINK |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; `getVotes(delegatee)` 0, no checkpoint, no delegate set, 0 veLEAK |
| `test_patched_delegationCannotMoveLockPower` (the same call made directly by a lock owner) | PASS: `delegate(uint256,uint256)` fails with empty data; neither the delegatee nor the owner has delegated power |
| `test_patched_lockCreationStillWorks` (functionality) | PASS: perpetual and non-perpetual locks are minted with their owner, amount, end time, flag and per-owner token list |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the exploit's `delegate` call,
which now reverts.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 57824-h-03-non-perpetual-locks-gaining-extra-delegation-power-pash_exp && forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **one perpetual lock passes the gate, yet both non-perpetual locks are delegated too, leaking 100e18 of extra delegation power to the delegatee**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

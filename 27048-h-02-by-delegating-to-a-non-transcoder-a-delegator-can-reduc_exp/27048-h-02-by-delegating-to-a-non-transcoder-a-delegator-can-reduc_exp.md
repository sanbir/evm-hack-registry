# Livepeer — By delegating to a non-transcoder, a delegator can reduce someone else's vote tally

> **Vulnerability classes:** see taxonomy below

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc_exp.sol](test/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc.md -->
<!-- date: 2023-08 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Missing isTranscoder check in vote override lets Bob cancel 1000 ungranted For votes and vote Against |
| **Protocol** | Livepeer |
| **Finding** | Code4rena · reporter **Banditx0x** |
| **Report** | [https://code4rena.com/reports/2023-08-livepeer](https://code4rena.com/reports/2023-08-livepeer) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident.

---

## TL;DR

1. Non-transcoder Alice votes For with 100; Carol For 5000 → For=5100.\n2. Bob delegates 1000 to Alice, votes Against.\n3. Override subtracts 1000 from For without Alice ever holding that weight.\n4. For=4100, Against=1000 — double influence.

## Diagrams

```mermaid
flowchart TD
    A[Setup vulnerable state] --> B[Trigger vulnerable path]
    B --> C[Harm asserted in run]
```

## Impact

Missing isTranscoder check in vote override lets Bob cancel 1000 ungranted For votes and vote Against

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc.md)
- [Code4rena report](https://code4rena.com/reports/2023-08-livepeer)
- Reduced synthetic: `test/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc.sol` (C2 local-deploy)

## Fix

**Subtract delegated weight only from a transcoder's tally.** `_handleVotesOverrides` subtracts a delegator's weight from the delegate's prior choice only when `isTranscoder[delegatee]` is true. Nothing else changes: storage layout and the external interface stay as they are, and a non-transcoder still votes with their own stake.

```diff
-    /// @dev VERBATIM vulnerable override — missing "delegate is transcoder" check.
+    /// @dev Subtract a delegator's weight only from a transcoder's prior tally.
     function _handleVotesOverrides(uint256 proposalId, address voter, uint256 _weight) internal {
         Bond memory bond = bonds[voter];
         address delegatee = bond.delegateAddress;

         // Self-delegating transcoder: no override of someone else
         bool voterIsTranscoder = (delegatee == voter) && isTranscoder[voter];
         if (voterIsTranscoder) {
             return;
         }

         Voter memory delegateVoter = proposalVoters[proposalId][delegatee];
-        // BUG: only checks hasVoted — does NOT require delegatee is a transcoder
-        if (delegateVoter.hasVoted) {
+        // Non-transcoders never received _weight in getVotes, so leave their tally.
+        if (delegateVoter.hasVoted && isTranscoder[delegatee]) {
             // this is a delegator overriding its delegated transcoder vote,
             // we need to update the current totals to move the weight of
             // the delegator vote to the right outcome.
             VoteType delegateSupport = delegateVoter.support;
             ProposalTally storage _tally = tallies[proposalId];

             if (delegateSupport == VoteType.Against) {
                 _tally.againstVotes -= _weight;
             } else if (delegateSupport == VoteType.For) {
-                _tally.forVotes -= _weight; // @> VULN: subtracts from non-transcoder tally that never included _weight
+                _tally.forVotes -= _weight; // transcoder tally included this delegated weight
             } else {
                 assert(delegateSupport == VoteType.Abstain);
                 _tally.abstainVotes -= _weight;
             }
         }
-        // FIX: if (delegateVoter.hasVoted && isTranscoder[delegatee]) { ... }
+        // A non-transcoder delegate is skipped: their choice never included _weight.
     }
```

**Why it stops the exploit.** Carol's 5000 For and Alice's 100 For still sum to 5100. Bob then votes Against with his own 1000. Alice is not a transcoder, so `getVotes` never added that 1000 to her tally, and the new condition skips the subtraction. For stays 5100 and Against becomes 1000. `Exploit.run` requires For to fall to 4100, so it reverts with `for reduced by ungranted weight` and the proposal tally is left at 0. When Alice is a transcoder, the same override still moves only Bob's 1000: For goes from 1100 to 100 and Against is 1000.

**Provenance.** This is the condition in the Code4rena recommendation for [H-02](https://github.com/code-423n4/2023-08-livepeer-findings/issues/96): subtract only when the delegate has voted and is a transcoder. Livepeer confirmed the finding and shipped a different shape. [PR 626](https://github.com/livepeer/protocol/pull/626) skips the override when the delegate does not self-delegate, and [PR 625](https://github.com/livepeer/protocol/pull/625) gives a delegator zero votes unless the delegate is a registered transcoder. In this reduction `demoteTranscoder` clears `isTranscoder` while Alice stays self-delegated, and `getVotes` still returns a non-transcoder's own stake. The tallies the finding calls correct are For 5100 and Against 1000. A self-delegation check would still subtract Bob's 1000, and zeroing votes would also drop Alice's 100 and Bob's 1000. The patch uses this file's `isTranscoder` flag, which is the predicate `getVotes` already uses.

**Verified with Foundry.** The patched copy is [patch/src/test/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc.sol](patch/src/test/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc.sol). [test/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc_patch.sol](test/27048-h-02-by-delegating-to-a-non-transcoder-a-delegator-can-reduc_patch.sol) runs the same `Exploit` against it. The original tests are the control.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_non_transcoder_override_cancels_ungranted_weight` (control, original code) | PASS: For 5100 before Bob, For 4100 after, Against 1000 |
| `test_control_transcoder_override_is_fair` (control, original code) | PASS: fair override leaves For 100 and Against 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `for reduced by ungranted weight`; For and Against stay 0 |
| `test_patched_nonTranscoderKeepsOthersFor` (Bob's Against does not cancel For) | PASS: For stays 5100, Against 1000 |
| `test_patched_transcoderOverrideStillFair` (override still works for a transcoder) | PASS: For 100, Against 1000 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed governor. "Go to the fix" stops on the `isTranscoder` check that skips the subtraction of Bob's 1000 from For.

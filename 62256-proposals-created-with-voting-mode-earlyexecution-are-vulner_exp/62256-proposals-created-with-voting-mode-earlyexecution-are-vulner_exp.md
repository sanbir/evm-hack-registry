# Aragon — EarlyExecution proposals vulnerable to flashloan vote attacks

> **Vulnerability classes:** vuln/governance/flashloan-vote · trigger/flash-loan · impact/unauthorized-execution

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/62256-proposals-created-with-voting-mode-earlyexecution-are-vulner_exp.sol](test/62256-proposals-created-with-voting-mode-earlyexecution-are-vulner_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62256-proposals-created-with-voting-mode-earlyexecution-are-vulner.md -->
<!-- date: 2025-07 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — anyone can early-execute an `EarlyExecution` proposal by flashloaning (or flashminting) lockable tokens, voting YES, unlocking, and repaying in one tx |
| **Protocol** | [Aragon](https://aragon.org) Lock-to-Vote governance plugin |
| **Vulnerable code** | `LockToVotePlugin` EarlyExecution path: succeed → `_execute` in the same vote tx |
| **Bug class** | Same-block flashloan governance capture |
| **Finding** | Spearbit — Aragon Security Review July 2025 · #62256 · reporter **Om Parikh** |
| **Report** | [Aragon-Spearbit-Security-Review-July-2025.pdf](https://github.com/spearbit/portfolio/blob/master/pdfs/Aragon-Spearbit-Security-Review-July-2025.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/62256-proposals-created-with-voting-mode-earlyexecution-are-vulner.md) |
| **Status** | Audit finding — fixed in PR 26 (EarlyExecution removed). Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `EarlyExecution` mode executes a proposal as soon as a YES vote pushes it over the support threshold.
2. If the lock token is flashloanable/flashmintable, an attacker can temporarily lock enough weight to cast that YES vote.
3. Inside the same transaction they unlock and repay the flashloan — no lasting stake.
4. The proposal action runs (here: drain a 5 REWARD treasury pot to the flash voter).
5. **HARM:** unauthorized early execution + treasury payout with zero lasting lock.

---

## The vulnerable code

```solidity
function _vote(...) internal {
    // tally YES/NO ...
    if (p.mode == VotingMode.EarlyExecution && _hasSucceeded(p)) {
        _execute(proposalId); // @> VULN: same-tx early execute after flashloaned YES
        // FIX: delay execute to a later block, or remove EarlyExecution (Aragon PR 26)
    }
}
```

Attack shape (finding PoC):

```
flashloan → lock → lockAndVote(YES) → early execute → unlock → repay
```

---

## Root cause

Early execution binds “proposal succeeded” to “execute now” without requiring economic finality of the voting weight. Ephemeral flashloaned weight is enough.

## Preconditions

- Proposal created with `VotingMode.EarlyExecution`.
- Lock token can be flashloaned or flashminted.
- Attacker can reach the support / min-participation thresholds with temporary weight.

## Attack walkthrough

1. Create EarlyExecution proposal: `treasury.payout(voter, 5 ether)`.
2. Flashmint 10 lock tokens to the FlashVoter.
3. `lockAndVote(YES, 10e18)` — threshold met → `_execute` runs.
4. Unlock and repay the flashmint.
5. Voter holds 5 REWARD; treasury is empty; locked balance is 0.

## Diagrams

```mermaid
sequenceDiagram
  participant A as FlashVoter
  participant F as FlashMinter
  participant P as LockToVotePlugin
  participant T as Treasury
  A->>F: flashLoan(10e18)
  F->>A: mint lock tokens
  A->>P: lockAndVote YES
  P->>P: EarlyExecution _execute
  P->>T: payout(voter, 5e18)
  T-->>A: 5 REWARD
  A->>P: unlock
  A->>F: repay 10e18
```

## Impact

- Any EarlyExecution proposal can be force-executed without lasting voter capital.
- DAO actions (transfers, permission grants, upgrades) become flashloan-triggerable.
- Aragon removed EarlyExecution rather than add a same-block delay.

## Fix

**Remove early execution from the vote path.** `LockToVotePlugin._vote` no longer calls `_execute` when an `EarlyExecution` vote makes the proposal succeed; a vote only updates the tally. Storage layout, the external interface and the `VotingMode` enum are unchanged. This is the fix Aragon shipped in [PR 26](https://github.com/aragon/lock-to-vote-plugin/pull/26) ("SB33: Removing the early execution mode").

```diff
             p.no += weight;
         }
 
-        // EarlyExecution: if the proposal has already succeeded, execute now
-        if (p.mode == VotingMode.EarlyExecution && _hasSucceeded(p)) {
-            _execute(proposalId); // @> VULN: same-tx early execute after flashloaned YES vote
-            // FIX: require a block delay between the succeeding vote and execute
-            //      (or remove EarlyExecution — Aragon's chosen fix in PR 26)
-        }
+        // FIX (Aragon PR 26): early execution is removed. A vote only updates the
+        // tally; it never executes the proposal in the same transaction.
     }
```

**Why it stops the exploit.** The attack still flashmints 10 lock tokens, locks them and votes YES, and the 10e18 YES weight still meets the 50% threshold. But the vote no longer runs the proposal's action, so `Treasury.payout` is never called before the voter unlocks and repays. The exploit's own check `require(plugin.isExecuted(proposalId), "proposal not executed")` then reverts the whole run: the treasury keeps its 5 REWARD and the flash voter receives 0.

**Provenance.** Spearbit's report suggested forbidding execution in the same block as the succeeding vote, tracked with a separate success flag. Aragon chose to remove the `EarlyExecution` voting mode instead (PR 26, merged 2025-08-21): it deleted the `_attemptEarlyExecution` call from `_vote`, the early-success branch of `_hasSucceeded` and the enum value. The patch applies the part that removes the bug in this reduced model, deleting the early-execution branch of `_vote`. The enum value is kept so the unchanged exploit still compiles and sends the same calldata; a proposal created in that mode now behaves like a `Standard` one.

**Verified with Foundry.** Patched source: [patch/src/test/62256-proposals-created-with-voting-mode-earlyexecution-are-vulner.sol](patch/src/test/62256-proposals-created-with-voting-mode-earlyexecution-are-vulner.sol). Tests: [test/62256-proposals-created-with-voting-mode-earlyexecution-are-vulner_patch.sol](test/62256-proposals-created-with-voting-mode-earlyexecution-are-vulner_patch.sol).

```bash
cd 62256-proposals-created-with-voting-mode-earlyexecution-are-vulner_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_flashloanEarlyExecute_drainsTreasury` (control, original code) | PASS: proposal executed, 5 REWARD moved from the treasury to the flash voter, 0 left locked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `proposal not executed`; treasury keeps 5 REWARD, voter has 0 |
| `test_patched_flashVoteCountedButNotExecuted` | PASS: the flash vote is tallied as 10e18 YES, the proposal is not executed and the treasury is untouched |
| `test_patched_lockVoteAndUnlockStillWork` (functionality) | PASS: honest voters lock and vote 7e18 YES / 3e18 NO, the tally is correct, and unlocking returns the 7 tokens |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops in `_vote` right after the YES weight is recorded, where the vulnerable code used to execute the proposal.

## Sources

- [AuditVault finding #62256](https://github.com/Auditware/AuditVault/blob/main/findings/62256-proposals-created-with-voting-mode-earlyexecution-are-vulner.md)
- [Spearbit Aragon July 2025 report](https://github.com/spearbit/portfolio/blob/master/pdfs/Aragon-Spearbit-Security-Review-July-2025.pdf)
- Fixed in Aragon PR 26 (EarlyExecution removed)

### Taxonomy (AuditVault)

- `severity/high` · `sector/governance` · `platform/spearbit` · `trigger/flash-loan`
- genome: flash-loan-attack · role-bypass · flashloan-callback-auth · proposal-state-check

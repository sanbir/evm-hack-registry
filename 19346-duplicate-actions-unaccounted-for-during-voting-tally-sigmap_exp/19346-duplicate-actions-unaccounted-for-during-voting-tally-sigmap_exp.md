# DXdao: split no-votes let a 50-vote action take a 100 token treasury

> **Vulnerability classes:** `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19346-duplicate-actions-unaccounted-for-during-voting-tally-sigmap.md -->
<!-- date: 2022-06 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Guild treasury of 100 tokens is transferred. Combined no votes were 80 against a yes of 50 |
| **Vulnerable contract** | `EnforcedBinaryGuild.createProposal` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2022-06 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Two no-action slots are tallied separately |

## TL;DR

`EnforcedBinaryGuild.createProposal` does `totalActions.add(1)` for the enforced no-vote, then `BaseERC20Guild` does `totalActions.add(1)` again because action 0 is already no. `totalVotes` has length 3. A 50-vote yes beats 40 and 40 on the two no slots, and the guild calls `transfer` of its 100 token balance. Summing the no slots would be 80 and the proposal would be rejected.

## The vulnerable code

```solidity
uint256 totalActions = 1;
totalActions = totalActions.add(1); // @> VULN: child adds a no-action the parent already adds
p.totalVotes = new uint256[](totalActions.add(1));
```

The parent line is the baseline. The child line is the duplicate. `endProposal` selects the maximum slot and does not add index 0 to the last index.

## Root cause

The no-action is inserted twice, once in the child and once in the parent, and the tally never reconciles those two indexes.

## Preconditions

- The proposal has one real action: transfer 100 tokens from the guild to the proposer.
- Votes are 40 on slot 0, 50 on slot 1, and 40 on slot 2.
- The guild holds 100 tokens.

## Attack walkthrough

1. Create the proposal. `totalVotes.length` is 3.
2. Cast the split no votes and the yes vote.
3. `endProposal` selects slot 1.
4. The guild calls `transfer` and its balance becomes 0.
5. The control creates a proposal without the extra add, puts 80 on the single no slot and 50 on yes, and `endProposal` reverts with `rejected`.

## Diagrams

```mermaid
flowchart TD
    A["Child adds one no-action"] --> B["Parent adds another slot"]
    B --> C["totalVotes length is 3"]
    C --> D["Votes are 40 no, 50 yes, 40 no"]
    D --> E["VULN tally does not sum the no slots"]
    E --> F["Guild transfers 100 tokens"]
```

## Impact

A proposal passes even though more weight voted no than yes, whenever the no weight is split across the two reject slots. Here that transfers the guild's entire 100 token treasury to the proposer. The contracts were later removed, which is the resolution recorded in the review.

## Remediation

Add the extra no-action in only one contract. If both slots remain, `endProposal` must sum index 0 and the last index before it picks a winner.

## Fix

**Reserve only the parent's no-action slot.** `EnforcedBinaryGuild.createProposal` no longer does `totalActions.add(1)`. It forwards the real action count, and `BaseERC20Guild` still allocates one extra slot at index 0 for the single no-vote. `endProposal` rejects only when that index wins, so the one real action can execute. Storage layout and the external interface are unchanged. This is the fix DXdao shipped in [PR 192](https://github.com/DXgovernance/dxdao-contracts/pull/192): delete the child that appended a second No action, and tally action 0 in the parent.

```diff
         for (uint256 i = 1; i < p.totalVotes.length; i++) {
             if (p.totalVotes[i] > p.totalVotes[best]) best = i; // STORY: argmax
         }
-        require(best != 0 && best != p.totalVotes.length - 1, "rejected");
+        require(best != 0, "rejected");
         (bool ok,) = p.to.call(p.data); // STORY: execute
         require(ok, "call");
         p.executed = true;
```

```diff
     function createProposal(address to, bytes memory data) external returns (uint256) {
         uint256 totalActions = data.length > 0 ? 1 : 0;
-        totalActions = totalActions.add(1); // @> VULN: child adds a no-action the parent already adds
-        return base.createProposal(to, data, totalActions);
+        return base.createProposal(to, data, totalActions); // index 0 is the only no-action
     }
```

**Why it stops the exploit.** `run()` creates a one-action transfer of the guild's 100 tokens and then `require`s `votesLength == 3` before it can split 40, 50 and 40. The patched child passes `totalActions` of 1, the parent allocates length 2, and that require reverts with `slots`. The call rolls back: the guild still holds 100e18 and the proposer holds 0. With the two-slot layout, 80 yes against 50 no on index 0 executes the transfer, and 80 no against 50 yes reverts with `rejected` and the guild keeps 100e18. Voting index 2 reverts out of bounds, so the second no slot is gone.

**Provenance.** [PR 192](https://github.com/DXgovernance/dxdao-contracts/pull/192) (merge `7c2747c`) removed `EnforcedBinaryGuild`, which appended a No action and incremented `totalActions`, and changed `BaseERC20Guild.endProposal` so a winning action 0 is `Rejected` while a real action can execute. Sigma Prime DXD-09 recommended not adding the extra `totalVotes` element in both the parent and the child; the review records the resolution as removing the two enforced-binary contracts. In this model the parent's `best != length - 1` check is that appended no slot, so it goes away with the extra `add(1)`. The `Exploit` is unchanged.

**Verified with Foundry.** The patched copy is [patch/src/test/19346-duplicate-actions-unaccounted-for-during-voting-tally-sigmap.sol](patch/src/test/19346-duplicate-actions-unaccounted-for-during-voting-tally-sigmap.sol). [test/19346-duplicate-actions-unaccounted-for-during-voting-tally-sigmap_patch.sol](test/19346-duplicate-actions-unaccounted-for-during-voting-tally-sigmap_patch.sol) runs the same `Exploit` against it. The original test is the control.

```bash
cd 19346-duplicate-actions-unaccounted-for-during-voting-tally-sigmap_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_split_no_votes_let_the_proposal_pass` (control, original code) | PASS: `votesLength` is 3, the proposal executes, the attacker receives 100e18 and the guild balance is 0 |
| `test_control_single_no_slot_rejects` (original code) | PASS: one no slot of 80e18 against a yes of 50e18 reverts `rejected`, guild keeps 100e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `slots`, guild balance stays 100e18, attacker 0, `drained` 0 |
| `test_patched_majorityYesExecutesAndMajorityNoRejects` (functionality) | PASS: length 2; index 2 reverts; 80e18 yes against 50e18 no transfers 100e18; 80e18 no against 50e18 yes reverts `rejected` and the guild keeps 100e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. **Go to the fix** lands on `createProposal`'s return, which forwards the real action count and does not add a second no-action.

## How to reproduce

```bash
cd 19346-duplicate-actions-unaccounted-for-during-voting-tally-sigmap_exp
forge test -vv
```

Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19346-duplicate-actions-unaccounted-for-during-voting-tally-sigmap.md
- Sigma Prime DXdao ERC20 guild review: https://github.com/sigp/public-audits/blob/master/dxdao/erc20-guild/review.pdf
- Taxonomy on the finding: genome duplicate-mutable-accounts, variant, role-bypass, account-ownership, pda-derivation. Tags severity/high, sector/governance, sector/token, platform/sigmaprime, vuln/pda/duplicate-mutable-accounts. The pda labels are the finding's stored tags. The mechanism is the duplicate no-action slot in the guild tally.


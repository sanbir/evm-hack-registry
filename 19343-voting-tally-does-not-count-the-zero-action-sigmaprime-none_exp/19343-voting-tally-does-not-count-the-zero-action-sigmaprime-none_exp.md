# DXdao ERC20Guild — the tally skips the zero action and pays 1000 GUILD

> **Vulnerability classes:** vuln/governance/proposal-manipulation · vuln/logic/wrong-condition · vuln/logic/incorrect-state-transition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19343-voting-tally-does-not-count-the-zero-action-sigmaprime-none.md -->
<!-- date: 2023-07 -->

## Key info

| | |
|---|---|
| **Protocol** | DXdao ERC20Guild |
| **Finding** | Sigma Prime ERC20Guild review, AuditVault 19343 |
| **Vulnerable code** | `ERC20Guild.endProposal` vote loop |
| **Harm** | 1000 GUILD is paid to action 1. The scanned total is 30, off by the 29 zero-action votes. That total is also 20 short of a 50-vote majority |
| **Chain** | local synthetic (audited Ethereum contracts) |

## TL;DR

`endProposal` chooses a winner by scanning `totalVotes` from index 1. Index 0 is the "no action" reject option. The loop never adds those ballots to the scanned total. `setConfig` also never requires the execution threshold to be at least 50 percent of locked voting power, which is the assumption the default winner of 0 depends on.

In this reduction, locked power is 100 and the threshold is 30. Action 0 has 29 votes and action 1 has 30. The scanned total is 30, which is off by 29 from the full total of 59. Action 1 clears the 30-vote bar and beats action 0, so the guild pays 1000 GUILD. The same votes against a 50-vote bar, which the fixed `setConfig` is the only value it will store, leave the winner at 0 and pay nothing. The deciding total of 30 is short of that bar by 20, and that gap flips the payout.

## The vulnerable code

The loop is the audited code. The comment in the report says action 0 is "no action".

```solidity
uint256 winning = 0;
uint256 i = 1;
// @> VULN: tally starts at i = 1, so the zero action is never scanned
for (i = 1; i < proposals[proposalId].totalVotes.length; i++) {
    scanned += proposals[proposalId].totalVotes[i];
    if (
        proposals[proposalId].totalVotes[i] >= getVotingPowerForProposalExecution() &&
        proposals[proposalId].totalVotes[i] > proposals[proposalId].totalVotes[winning]
    ) winning = i;
}
```

The fix the report gives for `setConfig`, which the control runs:

```solidity
require(percent >= 50, "required assumption by endProposal default voting tally");
```

## Root cause

The tally treats action 0 as a default rather than as a ballot total it has to scan. With an execution threshold below half of `totalLocked`, an action can clear the bar without a majority of voting power. Here the bar is `100 * 30 / 100 = 30`. Action 1 has exactly 30, which is greater than action 0's 29, so it wins. The 29 reject votes are the amount the scanned total is short: `30 + 29 = 59`.

## Preconditions

The guild's execution percent is 30, below the 50 the report says `endProposal` assumes. The proposal has already ended. Action 0 has 29 votes and action 1 has 30. The guild holds 1000 GUILD, which action 1 is allowed to pay out. No caller privilege is required to end a proposal.

## Attack walkthrough

1. Seed action 0 with 29 and action 1 with 30.
2. `endProposal` starts the loop at index 1. The scanned total becomes 30.
3. 30 meets the execution bar and is greater than 29, so the winner is action 1.
4. The guild transfers 1000 GUILD to the payout sink.
5. The winning total is 20 short of the 50-vote majority bar. The control with that bar pays 0.

## Diagrams

```mermaid
flowchart TD
    A["Seed 29 votes on action 0 and 30 on action 1"] --> B["Execution bar is 30 of 100 locked votes"]
    B --> C["VULN: loop starts at index 1"]
    C --> D["Scanned total is 30, off by the 29 zero-action votes"]
    D --> E["Action 1 wins and the guild pays 1000 GUILD"]
    E --> F["A 50-vote bar pays 0"]
```

## Impact

The sink receives 1000 GUILD that a majority of the 100 locked votes did not approve. The scanned vote total is 30 instead of 59, off by the 29 zero-action votes. Those 30 votes are also 20 short of the 50-vote majority the fixed configuration enforces, and that 20-vote gap is what changes the payout from 0 to 1000 GUILD.

## Remediation

Require `_votingPowerForProposalExecution >= 50` in `setConfig`, or tally from index 0 and keep a winner only when its votes are a majority of locked power. Sigma Prime records the fix on PR 192.

## Fix

**Count action 0 and require a majority of locked votes.** `endProposal` now adds every `totalVotes` entry, including action 0, and a non-zero action wins only when its votes are at least half of `totalLocked`. The stored `executionPercent` stays 30, so `getVotingPowerForProposalExecution()` still returns 30; the 50-vote floor is local to the tally. Storage layout and the external interface are unchanged. `ERC20GuildFixed` is untouched.

```diff
     function endProposal(bytes32 proposalId) external {
         require(proposals[proposalId].endTime < block.timestamp, "open");
         uint256 winning = 0;
-        uint256 i = 1;
+        uint256 i = 0;
         uint256 scanned = 0;
-        // @> VULN: tally starts at i = 1, so the zero action is never scanned
-        for (i = 1; i < proposals[proposalId].totalVotes.length; i++) {
+        // FIX: count action 0, and floor the bar at half of totalLocked (DXD-06).
+        uint256 needed = getVotingPowerForProposalExecution();
+        uint256 majority = (totalLocked * 50) / 100;
+        if (needed < majority) needed = majority;
+        for (i = 0; i < proposals[proposalId].totalVotes.length; i++) {
             scanned += proposals[proposalId].totalVotes[i];
             if (
-                proposals[proposalId].totalVotes[i] >= getVotingPowerForProposalExecution() &&
+                proposals[proposalId].totalVotes[i] >= needed &&
                 proposals[proposalId].totalVotes[i] > proposals[proposalId].totalVotes[winning]
             ) winning = i;
         }
```

**Why it stops the exploit.** The attack seeds 29 votes on action 0 and 30 on action 1, with 100 locked. The old loop scanned only the 30 and paid 1000 GUILD because 30 met the stored bar and beat 29. The patched tally scans 59. `needed` is 50, so action 1's 30 votes fail the check, `winningAction` stays 0, and `paid` stays 0. `run()` then requires `scanned + omitted == 59`. Scanned is 59 and the action-0 getter is still 29, so that check reverts with `full total` and the guild keeps its 1000 GUILD. A later action with 60 votes, above half of the 100 locked and above action 0, still pays the 1000 GUILD. 40 votes, which clear the stored 30 bar, pay nothing.

**Provenance.** Sigma Prime DXD-06 recommends tallying from `i = 0`, or `require(_votingPowerForProposalExecution >= 50)` in `setConfig` ([review.pdf](https://github.com/sigp/public-audits/blob/master/reports/dxdao/erc20-guild/review.pdf)). The report's resolution says the issue was fixed on [PR 192](https://github.com/DXgovernance/dxdao-contracts/pull/192). That pull request makes option 0 a real No vote and starts the loop at 0. Current `BaseERC20Guild.endProposal` on `main` still elects a later option when it meets `getVotingPowerForProposalExecution()` and strictly beats option 0, so 30 versus 29 at a 30 percent bar still wins. This contract has no `setConfig`, and `executionPercent` is already 30, so the patch floors the bar inside `endProposal` at half of `totalLocked` and counts action 0 in the scan. The Remediation note that Sigma Prime records the fix on PR 192 is what the report says; that pull request is not the 50 percent `setConfig` require.

**Verified with Foundry.** The patched copy is [patch/src/test/19343-voting-tally-does-not-count-the-zero-action-sigmaprime-none.sol](patch/src/test/19343-voting-tally-does-not-count-the-zero-action-sigmaprime-none.sol). [test/19343-voting-tally-does-not-count-the-zero-action-sigmaprime-none_patch.sol](test/19343-voting-tally-does-not-count-the-zero-action-sigmaprime-none_patch.sol) runs the same `Exploit` against it. The original tests are the control.

```bash
cd 19343-voting-tally-does-not-count-the-zero-action-sigmaprime-none_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_zero_action_omitted_and_payout_flips` (control, original code) | PASS: action 1 wins, scanned total 30, sink receives 1000 GUILD |
| `test_patched_exploitBlocked` (same votes, patched code) | PASS: scanned 59, winner 0, paid 0, treasury keeps 1000 GUILD; `run()` reverts with `full total` |
| `test_patched_majorityStillPays` (functionality) | PASS: 40 votes pay 0; 60 votes win and pay 1000 GUILD |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed tally. "Go to the fix" stops on the comparison that rejects action 1's 30 votes.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19343-voting-tally-does-not-count-the-zero-action-sigmaprime-none.md
- Sigma Prime report: https://github.com/sigp/public-audits/blob/master/reports/dxdao/erc20-guild/review.pdf
- Audited commit: `DXgovernance/dxdao-contracts` `54410e2` (tag v1.0.0)

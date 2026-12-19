# Smoothly — one operator's second vote counts as 2 and pays 1000

> **Vulnerability classes:** vuln/governance/proposal-manipulation · vuln/logic/incorrect-state-transition · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/26460-c-01-operators-can-cast-an-extra-vote-to-get-voting-majority.md -->
<!-- date: 2023-08 -->

## Key info

| | |
|---|---|
| **Protocol** | Smoothly PoolGovernance |
| **Finding** | Pashov C-01, AuditVault 26460 |
| **Vulnerable code** | `PoolGovernance.proposeEpoch` |
| **Harm** | A count of 2, one higher than the stake of 1, passes a 3-operator vote and pays 1000 POOL |
| **Chain** | local synthetic |

## TL;DR

Three operators need 66 percent. One operator votes twice for the same choice. `proposeEpoch` increments `voteCounter` before it removes the previous vote, so the second call sees a count of 2. That is one higher than the operator's stake of 1. `2 * 100 / 3` is 66, so the proposal executes and pays 1000. The stored counter is then decremented back to 1. The control removes the old vote first, the second count stays 1, and nothing is paid.

## The vulnerable code

```solidity
bytes32 prevVote = votes[epochNumber][msg.sender];
// @> VULN: the new vote is counted before the previous vote is removed
uint256 count = ++voteCounter[epochNumber][vote];
votes[epochNumber][msg.sender] = vote;
if (prevVote != bytes32(0)) --voteCounter[epochNumber][prevVote];
```

The control increments only after the previous vote is removed. The threshold uses that later `count`.

## Root cause

The value compared with the 66 percent bar is the pre-decrement count. A repeat of the same vote increments and then decrements the same slot, so the stored total returns to 1, but the decision already used 2.

## Preconditions

`operators.length` is 3. The caller is one operator. The choice is the same bytes32 both times. The treasury holds 1000e18. No time warp is required.

## Attack walkthrough

1. Three operators are registered.
2. The first vote sets the count to 1. 33 percent does not execute.
3. The second vote increments to 2, passes 66 percent, and transfers 1000e18.
4. The late decrement leaves the stored counter at 1. `lastCount` is still 2.

## Diagrams

```mermaid
flowchart TD
    A["Three operators, one stake each"] --> B["First vote counts as 1 and does not pass"]
    B --> C["VULN: second vote increments before removing the old vote"]
    C --> D["Threshold sees 2, one higher than the stake"]
    D --> E["66 percent passes and 1000 is paid"]
```

## Impact

A single operator of three moves 1000e18 out of the treasury. The proposal flips from not executed to executed. The control counts the repeat as 1, leaves `executed` false, and keeps the 1000e18.

## Remediation

Increment `voteCounter` only after the previous vote has been removed, which is the diff in the report.

## Fix

**Count a vote only after the previous vote is removed.** `proposeEpoch` decrements the caller's previous `voteCounter` entry before it increments the new one, and the 66 percent check uses that later count. Storage layout and the external interface stay the same. This is the reorder Smoothly shipped in the [fixes review commit 028ba5e](https://github.com/Smoothly-Protocol/contracts/commit/028ba5e7eda683f60efd7867d18d1a32f6f16376).

```diff
    function proposeEpoch(bytes32 vote) external {
        bytes32 prevVote = votes[epochNumber][msg.sender];
-        // @> VULN: the new vote is counted before the previous vote is removed
-        uint256 count = ++voteCounter[epochNumber][vote];
        uint256 operatorsLen = operators.length;
        votes[epochNumber][msg.sender] = vote;
        if (prevVote != bytes32(0)) --voteCounter[epochNumber][prevVote];
+        // FIX: count the vote only after the previous one has been removed
+        uint256 count = ++voteCounter[epochNumber][vote];
        lastCount = count;
        if (count * 100 / operatorsLen >= 66) {
            executed = true;
            token.transfer(payee, payout);
        }
    }
```

**Why it stops the exploit.** The second call used to increment the counter to 2 and compare that 2 with the bar, then decrement the same slot back to 1. `2 * 100 / 3` is 66, so the treasury transferred 1000e18. The decrement now runs first, the increment stores 1, and `1 * 100 / 3` is 33, so nothing is transferred. `Exploit.run` still requires `lastCount == 2` and reverts with `one higher than the stake`. That revert rolls the run back: the sink holds 0 and the treasury keeps 1000e18.

**Provenance.** Pashov C-01 is marked Fixed in Smoothly's fixes review. The recommendation and the shipped `proposeEpoch` both move `uint256 count = ++voteCounter[epochNumber][vote]` to after the previous-vote decrement. Commit 028ba5e also reverts when `operators.length == 1` (finding L-01) and changes reward withdrawal. Those are other findings; this PoC has three operators, so the patch is only the count reorder. `PoolGovernanceFixed`, the control that already counted after the removal, is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/26460-c-01-operators-can-cast-an-extra-vote-to-get-voting-majority.sol](patch/src/test/26460-c-01-operators-can-cast-an-extra-vote-to-get-voting-majority.sol);
[test/26460-c-01-operators-can-cast-an-extra-vote-to-get-voting-majority_patch.sol](test/26460-c-01-operators-can-cast-an-extra-vote-to-get-voting-majority_patch.sol)
runs the same `Exploit` against it.

```bash
cd 26460-c-01-operators-can-cast-an-extra-vote-to-get-voting-majority_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_second_vote_counts_as_two_and_pays` (control, original code) | PASS: `lastCount` 2, stored counter 1, `executed` true, sink receives 1000e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `one higher than the stake`; sink 0, treasury keeps 1000e18 |
| `test_patched_repeatCountsOnceAndMajorityPays` (functionality) | PASS: a repeat stays at `lastCount` 1 and pays 0; switching choices clears the old counter; two of three reach `lastCount` 2 and pay 1000e18 once |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `proposeEpoch`. "Go to the fix" stops on the increment that now runs after the previous vote is removed; on the second vote that line stores 1.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/26460-c-01-operators-can-cast-an-extra-vote-to-get-voting-majority.md
- Pashov report: https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-08-01-Smoothly.md

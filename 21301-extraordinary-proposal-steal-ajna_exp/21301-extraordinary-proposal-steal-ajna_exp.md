# Ajna ExtraordinaryFunding — caller-supplied voter accounts drain the treasury

> **Vulnerability classes:** vuln/governance/proposal-manipulation · vuln/access-control/missing-owner-check
>
> **Reproduction:** local synthetic Foundry reduction; the complete passing trace is in [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am.md -->
<!-- date: 2023-04 -->

## Key info

| Field | Value |
|---|---|
| Loss | One caller fabricates 1,000 votes and transfers the entire modeled AJNA treasury. |
| Vulnerable contract | `ExtraordinaryFunding.voteExtraordinary` in [test/21301-extraordinary-proposal-steal-ajna.sol](test/21301-extraordinary-proposal-steal-ajna.sol) |
| Attacker EOA | `0x1111111111111111111111111111111111111111` |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.run()` |
| Chain · block · date | Ethereum model · block 0 · synthetic |
| Compiler | Solidity `^0.8.24` |
| Bug class | Extraordinary vote account not bound to caller |

## TL;DR

`voteExtraordinary(account_, proposalId_)` credits the nominated account's voting power rather than `msg.sender`. A contract can loop over every holder, reach the threshold, and execute a treasury transfer.

## Background

Extraordinary proposals are intentionally fast and one-way. That makes correct voter identity binding essential; delegated voting power must be explicit and non-forgeable.

## The vulnerable code

```solidity
function voteExtraordinary(address account, uint256 proposalId) external returns (uint256 votesCast) {
    require(!voted[proposalId][account], "already voted");
    // @> VULN: caller can nominate any account instead of msg.sender.
    voted[proposalId][account] = true;
    votesCast = votingPower[account];
}
```

## Root cause

The API treats `account` as an authenticated voter identity without requiring a delegation signature or `account == msg.sender`.

## Preconditions

- Holders have voting power recorded in the grant fund.
- The attacker can create an extraordinary proposal.
- `voteExtraordinary` accepts arbitrary account arguments.

## Attack walkthrough

1. Fund the grant with 1,000 AJNA and assign power to three holders.
2. The attacker calls `voteExtraordinary` three times naming those holders.
3. Threshold passes and `executeExtraordinary` transfers all AJNA; see [output.txt:4](output.txt#L4).

## Diagrams

```mermaid
flowchart TD
    A[Attacker contract] -->|vote Holder A| G[GrantFund]
    A -->|vote Holder B| G
    A -->|vote Holder C| G
    G --> T{Threshold reached}
    T -->|execute| X[AJNA treasury drained]
```

## Remediation

Use `msg.sender` as the voter identity, or require a valid delegation signature tied to `account`. Add invariants that total votes cannot exceed caller-authorized voting power.

## Fix

**Only the caller can cast their own extraordinary vote.** `voteExtraordinary` requires `account == msg.sender` before it records a vote. Storage layout and the function's arguments are unchanged. This is the rule Ajna shipped in [ajna-grants PR #57](https://github.com/ajna-finance/ajna-grants/commit/d4749c548c3f2fc64a3a3613fcc8db33a36cbb02): `voteExtraordinary` votes only as `msg.sender`.

```diff
     function voteExtraordinary(address account, uint256 proposalId) external returns (uint256 votesCast) {
         require(!voted[proposalId][account], "already voted");
-        // @> VULN: caller can nominate any account instead of msg.sender.
+        require(account == msg.sender, "voter must be caller");
         voted[proposalId][account] = true;
         votesCast = votingPower[account];
         proposals[proposalId].votes += votesCast;
     }
```

**Why it stops the exploit.** `Exploit.run()` still calls `voteExtraordinary(HOLDER_A, proposalId)` first. `HOLDER_A` is not the caller, so the call reverts with `voter must be caller`. The 400, 350 and 250 of holder power are not added, `executeExtraordinary` is never reached, and the attacker receives no AJNA. In the patched Foundry test the revert rolls the whole `run()` back: `stolen` stays 0, the attacker's AJNA balance stays 0, and proposal 0 has 0 votes and is not executed.

**Provenance.** Trail of Bits TOB-AJNA-6 recommended replacing the `account` argument with `msg.sender`. Ajna did that in commit `d4749c5` (PR #57): the function became `voteExtraordinary(uint256)` and votes as `msg.sender`, and the new test checks that an attacker cannot vote on behalf of other addresses. This model keeps the two-argument call the exploit already makes and rejects any `account` other than the caller, which is the same rule. The parameter is not removed, so the call still enters the function. Extraordinary funding was deleted later (commit `07b4ae3`); that removal is not this fix.

**Verified with Foundry.** The patched copy is [patch/src/test/21301-extraordinary-proposal-steal-ajna.sol](patch/src/test/21301-extraordinary-proposal-steal-ajna.sol). [test/21301-extraordinary-proposal-steal-ajna_patch.sol](test/21301-extraordinary-proposal-steal-ajna_patch.sol) runs the same `Exploit` against it. The original test is the control.

```bash
cd evm-hack-registry/21301-extraordinary-proposal-steal-ajna_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_arbitrary_account_argument_fabricates_extraordinary_votes` (control, original code) | PASS: `stolen` is 1000 and the grant fund's AJNA balance is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `voter must be caller`; `stolen` is 0, the attacker holds 0 AJNA, proposal 0 has 0 votes and is not executed |
| `test_patched_holdersVoteAsThemselvesAndExecute` (honest votes) | PASS: a vote for another account reverts; Alice's 600 and Bob's 400 reach the threshold of 1000 and the recipient receives 1000 AJNA; a second vote by Alice reverts with `already voted` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed grant fund. "Go to the fix" stops on `voteExtraordinary(HOLDER_A, proposalId)`, the call that now reverts.

## How to reproduce

```bash
cd evm-hack-registry/21301-extraordinary-proposal-steal-ajna_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding #21301](https://github.com/Auditware/AuditVault/blob/main/findings/21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am.md)
- [Trail of Bits Ajna review](https://github.com/trailofbits/publications/blob/master/reviews/2023-04-ajnalabs-securityreview.pdf)
- [Synthetic test](test/21301-extraordinary-proposal-steal-ajna.sol)

*Reference: https://github.com/trailofbits/publications/blob/master/reviews/2023-04-ajnalabs-securityreview.pdf*

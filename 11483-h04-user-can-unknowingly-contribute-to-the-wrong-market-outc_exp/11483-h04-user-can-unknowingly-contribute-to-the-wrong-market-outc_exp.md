# 1,000 REP is credited to outcome A when the user paid for B

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/incorrect-state-transition
>
> **Reproduction:** self-contained synthetic Foundry reduction; see [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/11483-h04-user-can-unknowingly-contribute-to-the-wrong-market-outc.md -->
<!-- date: 2020-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1,000 REP the user sent for outcome B is credited to outcome A |
| **Vulnerable contract** | `Market.getOrCreate` called from `contributeToTentative` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2020-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `disavowCrowdsourcers` leaves `preemptiveDisputeCrowdsourcer` pointing at the old outcome |

## TL;DR

`disavowCrowdsourcers` resets the dispute chain to the initial reporter and does not clear `preemptiveDisputeCrowdsourcer`. After a fork, the tentative winner can be outcome B while the preemptive crowdsourcer still supports outcome A. `contributeToTentative` checks that the user's numerators hash to the current tentative outcome, then calls `getOrCreate` with `overload = true`. That path returns the preemptive crowdsourcer and ignores the hash. 1,000 REP is credited to A. A market that clears the preemptive crowdsourcer in `disavow` credits the same 1,000 REP to B.

## Background

OpenZeppelin reviewed Augur Core v2 components at commit `67c0fec95e65fca8d27751f28a6c06e5247978c6` and published the report on 27 February 2020. A preemptive dispute crowdsourcer lets users bond REP toward the tentative winning outcome before a dispute opens. If another market forks, non-forking markets disavow their crowdsourcers and the initial reporter becomes tentative again. That reporter's payout can differ from the preemptive crowdsourcer. The user who then calls `contributeToTentative` with the new tentative numerators still funds the old one.

## The vulnerable code

```solidity
function disavowCrowdsourcers() public virtual {
    require(forking, "fork");
    Crowdsourcer initialReporter = participants[0];
    delete participants;
    participants.push(initialReporter);
}

function getOrCreate(bytes32 hash, uint256[] memory nums, bool overload) internal returns (Crowdsourcer crowdsourcer) {
    // @> VULN: overload returns the preemptive crowdsourcer and ignores the payout hash the user just paid for
    emit Routed(hash, address(preemptiveDisputeCrowdsourcer)); crowdsourcer = overload ? preemptiveDisputeCrowdsourcer : Crowdsourcer(address(0));
```

The audited `disavowCrowdsourcers` deletes `participants` and pushes the initial reporter. It does not assign `preemptiveDisputeCrowdsourcer = 0`. The audited `getOrCreateDisputeCrowdsourcer` uses the preemptive crowdsourcer whenever `_overload` is true, which is how `contributeToTentative` calls it. The payout hash is only used when that slot is empty.

## Root cause

Two pieces of state are supposed to describe the same tentative outcome: the last reporting participant, and the preemptive crowdsourcer. Disavow updates the first and not the second. The contribute path checks the first, then writes the user's REP into the second.

## Preconditions

- Outcome A is `[0, 1]`. Outcome B is `[1, 0]`. Their hashes differ.
- The preemptive crowdsourcer was created for A. The initial reporter is B. A later participant made A tentative.
- Another market is forking, so `disavowCrowdsourcers` is allowed. The market is not the forking market.
- The user approves the market for 1,000 REP and passes B's numerators, which now match the tentative winner.

## Attack walkthrough

1. Disavow resets `participants` to the initial reporter. The preemptive crowdsourcer is still the outcome A contract ([output.txt](output.txt)).
2. The user calls `contributeToTentative` with B's numerators and 1,000 REP. The hash check passes because the tentative winner is B.
3. `getOrCreate` returns the preemptive crowdsourcer. `lastHash` is A's hash, not B's. `lastAmount` is 1000000000000000000000 ([output.txt:7](output.txt)). The credited hash is A ([output.txt:9](output.txt)) and it differs from the requested hash ([output.txt:11](output.txt)). Outcome A's REP balance is the same 1,000 ([output.txt:15](output.txt)).
4. Control: the fixed market's disavow also sets `preemptiveDisputeCrowdsourcer` to zero. The same contribution creates a crowdsourcer for B. `controlStake` is 1000000000000000000000 ([output.txt:13](output.txt)).
5. `[PASS]` ([output.txt:4](output.txt)).

## Diagrams

```mermaid
flowchart TD
    Disavow["Disavow resets the tentative winner to outcome B"] --> Stale["Preemptive crowdsourcer still supports outcome A"]
    Stale --> Pay["User contributes 1000 REP for outcome B"]
    Pay --> Check["Hash check passes against the new tentative winner"]
    Check --> Route["Overload returns the stale crowdsourcer"]
    Route --> Wrong["1000 REP is credited to outcome A"]
    Wrong --> Fix["Fixed disavow clears the preemptive crowdsourcer"]
    Fix --> Right["The same 1000 REP is credited to outcome B"]
```

## Impact

The user spends 1,000 REP intending to back outcome B. Outcome A's crowdsourcer balance increases by 1000000000000000000000 and B receives none of that contribution. Those funds support a payout the user did not select. After the preemptive slot is cleared, the same call credits 1,000 REP to a crowdsourcer whose hash is B.

## Remediation

Clear `preemptiveDisputeCrowdsourcer` inside `disavowCrowdsourcers`. That is what Augur did in PR 5564. The fixed market in this reduction does the same assignment, and the following `contributeToTentative` then creates a crowdsourcer for the hash the user passed.

```diff
 function disavowCrowdsourcers() public {
     delete participants;
     participants.push(initialReporter);
+    preemptiveDisputeCrowdsourcer = IDisputeCrowdsourcer(0);
     clearCrowdsourcers();
 }
```

## Fix

**Clear the preemptive dispute crowdsourcer when the market disavows its crowdsourcers.**
`Market.disavowCrowdsourcers` gains one assignment, `preemptiveDisputeCrowdsourcer = Crowdsourcer(address(0))`.
That is the only change: the storage layout, the interface, `contributeToTentative` and
`getOrCreate` are as before. This is the fix Augur shipped in
[PR #5564](https://github.com/AugurProject/augur/pull/5564/files) (commit
[6ee5001](https://github.com/AugurProject/augur/commit/6ee5001d8cbf3ac23d286e49bbfd4f37c5ba02c2),
"disavow the preemptive crowdsourcer correctly").

```diff
     function disavowCrowdsourcers() public virtual {
         require(forking, "fork");
+        preemptiveDisputeCrowdsourcer = Crowdsourcer(address(0));
         Crowdsourcer initialReporter = participants[0];
         delete participants;
         participants.push(initialReporter);
```

**Why it stops the exploit.** The harm needs the preemptive slot to still hold the outcome A
crowdsourcer after disavow has made outcome B tentative, so that `getOrCreate(..., true)` routes a
contribution for B into it. With the fix, disavow empties the slot. The run's check that the
preemptive crowdsourcer is still the outcome A contract (`require(..., "stale")`) reverts and the
whole run is rolled back: outcome A's crowdsourcer holds 0 REP and the user keeps its 2,000 REP.
On the same patched market, disavow followed by a 1,000 REP contribution with B's numerators
creates a new crowdsourcer whose hash is B, and the 1,000 REP lands there.

**Provenance.** OpenZeppelin's recommendation (Augur Core v2 components, H04) is to reset
`preemptiveDisputeCrowdsourcer` in `disavowCrowdsourcers`; Augur did exactly that in PR #5564.
In the real `Market.sol` the commit adds `preemptiveDisputeCrowdsourcer = IDisputeCrowdsourcer(0);`
right after `clearCrowdsourcers();` (the Remediation diff above shows it one line earlier, before
`clearCrowdsourcers()`; the effect is the same). This reduction's `disavowCrowdsourcers` has no
`clearCrowdsourcers()` or REP-bond logic, so the patch puts the assignment right after
`require(forking)`. The function makes no external call, so the order of the two storage writes
does not change the result; the placement also keeps the Playground's fix marker on the added line
(with via-IR, a trailing assignment is attributed to the preceding `push`). The reduction's
`FixedMarket`, which zeroes the slot for the PoC's control, is left unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/11483-h04-user-can-unknowingly-contribute-to-the-wrong-market-outc.sol](patch/src/test/11483-h04-user-can-unknowingly-contribute-to-the-wrong-market-outc.sol);
[test/11483-h04-user-can-unknowingly-contribute-to-the-wrong-market-outc_patch.sol](test/11483-h04-user-can-unknowingly-contribute-to-the-wrong-market-outc_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_tentative_contribution_lands_on_outcome_A` (control, original code) | PASS: 1000000000000000000000 credited to outcome A, credited hash is A, the control market credits 1000000000000000000000 to B |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `stale`; outcome A holds 0 REP, the user keeps 2,000 REP; disavow then a B contribution credits 1000000000000000000000 to a crowdsourcer whose hash is B |
| `test_patched_preemptiveCrowdsourcerStillPools` (functionality) | PASS: without a disavow, contributions to tentative A pool in the existing preemptive crowdsourcer; a contribution for B is still rejected with `not tentative`; after disavow, a new B crowdsourcer becomes the preemptive one and two contributions pool there (2,000 REP) |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed market. "Go to the fix" stops on the new line in `disavowCrowdsourcers`
that clears the preemptive crowdsourcer.

## How to reproduce

```bash
cd 11483-h04-user-can-unknowingly-contribute-to-the-wrong-market-outc_exp
forge test -vv
```

## Sources

- AuditVault finding: [11483-h04-user-can-unknowingly-contribute-to-the-wrong-market-outc](https://github.com/Auditware/AuditVault/blob/main/findings/11483-h04-user-can-unknowingly-contribute-to-the-wrong-market-outc.md)
- OpenZeppelin, Augur Core v2 Audit: Components, 27 February 2020: https://www.openzeppelin.com/news/augur-core-v2-audit-components
- `AugurProject/augur` `67c0fec95e65fca8d27751f28a6c06e5247978c6` `packages/augur-core/source/contracts/reporting/Market.sol` `disavowCrowdsourcers`, `contributeToTentative`, `getOrCreateDisputeCrowdsourcer`
- Fix: https://github.com/AugurProject/augur/pull/5564/files

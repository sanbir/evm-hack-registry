# Ajna: one caller votes every delegate and drains the grant treasury

> **Vulnerability classes:** `vuln/logic/state-update`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am.md -->
<!-- date: 2023-04 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 250000000 AJNA moved from the grant fund to the attacker |
| **Vulnerable contract** | `GrantFund.voteExtraordinary` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-04 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Vote cast for an arbitrary account |

## TL;DR

`voteExtraordinary(account_, proposalId_)` never checks that `account_` is `msg.sender`. The attacker names every delegated holder, the proposal crosses the threshold, and `executeExtraordinary` transfers the treasury in the same transaction. The attacker receives 250000000 AJNA. The fund is left at 0.

## Background

Trail of Bits' April 2023 Ajna review, extraordinary funding. Holders must `delegate` before their balance counts. An extraordinary proposal can only be voted yes, only once per account, and for that account's full voting power. The report's `DrainGrantFund` passes a list of holders into `voteExtraordinary` and then calls `executeExtraordinary`. The treasury figure in the report is 250000000 AJNA. This run uses that amount. Alice has delegated 60 and Bob 40. The attacker holds none of it.

## The vulnerable code

```solidity
function voteExtraordinary(address account_, uint256 proposalId_) external returns (uint256 votesCast_) {
    votesCast_ = _extraordinaryFundingVote(account_, proposalId_); // @> VULN
}
```

`_extraordinaryFundingVote` then does `token.votes(account_)` and adds that number to the proposal.

```diff
- function voteExtraordinary(address account_, uint256 proposalId_) external returns (uint256) {
-     return _extraordinaryFundingVote(account_, proposalId_);
- }
+ function voteExtraordinary(uint256 proposalId_) external returns (uint256) {
+     return _extraordinaryFundingVote(msg.sender, proposalId_);
+ }
```

## Root cause

The account whose voting power is consumed is a function argument. Nothing ties it to the caller, so one address can submit every delegated balance.

## Preconditions

- At least one holder has called `delegate`. Here Alice and Bob have.
- The grant fund holds the tokens the proposal transfers. Here that is 250000000 AJNA.
- The execution threshold is reachable by summing those delegated balances. Here the bar is half of 100, and the two holders sum to 100.

## Attack walkthrough

1. The attacker proposes a transfer of the whole treasury to themselves.
2. `voteExtraordinary(alice)` loads Alice's 60 votes. The caller is not Alice.
3. `voteExtraordinary(bob)` adds Bob's 40. The proposal has 100 votes.
4. `executeExtraordinary` transfers 250000000 AJNA to the attacker. The fund balance is 0.

## Diagrams

```mermaid
flowchart TD
    A["Alice and Bob have delegated their AJNA"] --> B["Attacker proposes a treasury transfer to self"]
    B --> C["VULN: voteExtraordinary is called with each holder address"]
    C --> D["The proposal sums 100 of 100 delegated votes"]
    D --> E["executeExtraordinary transfers 250000000 AJNA"]
    E --> F["Attacker holds the treasury and the fund is empty"]
```

## Impact

The attacker, who has no voting power, receives the entire 250000000 AJNA treasury. Alice and Bob did not vote. A caller with no delegated balance cannot vote as themselves: that call reverts with `no votes` in the control.

## Remediation

Replace the `account_` argument with `msg.sender`, so a caller can cast only their own delegated balance.

## Fix

**Count only the caller's own delegated votes.** `voteExtraordinary` no longer takes an `account_` argument. It passes `msg.sender` into `_extraordinaryFundingVote`, so a caller casts only their own delegated balance. The storage layout is unchanged, and `proposeExtraordinary` and `executeExtraordinary` are unchanged. This is the fix Ajna shipped for TOB-AJNA-6 ([ajna-grants commit d4749c5](https://github.com/ajna-finance/ajna-grants/commit/d4749c548c3f2fc64a3a3613fcc8db33a36cbb02)). That commit also inlines the helper; this patch keeps `_extraordinaryFundingVote` and removes the account argument.

```diff
-    function voteExtraordinary(address account_, uint256 proposalId_) external returns (uint256 votesCast_) {
-        votesCast_ = _extraordinaryFundingVote(account_, proposalId_); // @> VULN: account_ is not msg.sender, so any caller votes for every delegate
-        // FIX: replace account_ with msg.sender
+    function voteExtraordinary(uint256 proposalId_) external returns (uint256 votesCast_) {
+        votesCast_ = _extraordinaryFundingVote(msg.sender, proposalId_); // FIX: only msg.sender's delegated balance is counted
+        // account_ is removed: a caller cannot name another holder.
     }
```

The patched `Exploit` still sends `voteExtraordinary(address,uint256)`. The call goes through a one-function interface, because the patched `GrantFund` no longer declares that function:

```diff
-        fund.voteExtraordinary(address(alice), proposalId); // S2
-        fund.voteExtraordinary(address(bob), proposalId);
+        IVoteExtraordinary(address(fund)).voteExtraordinary(address(alice), proposalId); // S2
+        IVoteExtraordinary(address(fund)).voteExtraordinary(address(bob), proposalId);
```

**Why it stops the exploit.** The attack calls `voteExtraordinary` with Alice and then Bob, so their 60 and 40 delegated votes are counted and `executeExtraordinary` transfers 250000000 AJNA. After the fix the fund has no function for `voteExtraordinary(address,uint256)` and no fallback. The call for Alice reverts with empty data, and `run()` reverts with it. The proposal rolls back. The attacker balance stays 0 and the fund keeps 250000000 AJNA. Neither holder is marked as having voted.

**Provenance.** Trail of Bits recommended replacing the account argument with `msg.sender` (TOB-AJNA-6). Ajna shipped that in PR [#57](https://github.com/ajna-finance/ajna-grants/pull/57) ([commit d4749c548c3f2fc64a3a3613fcc8db33a36cbb02](https://github.com/ajna-finance/ajna-grants/commit/d4749c548c3f2fc64a3a3613fcc8db33a36cbb02)): `voteExtraordinary(uint256)` votes `msg.sender`. The commit inlines `_extraordinaryFundingVote`; this synthetic keeps the helper, because passing `msg.sender` is the change that stops one caller from voting as every holder. Ajna later removed extraordinary funding in PR [#91](https://github.com/ajna-finance/ajna-grants/pull/91). This patch is the argument change from commit d4749c5. The interface is only on the patched `Exploit`, so the same selector is still sent.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am.sol](patch/src/test/21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am.sol).
[test/21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am_patch.sol](test/21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am_patch.sol)
runs the same `Exploit` against it.

```bash
cd 21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_votes_every_holder_and_drains_treasury` (control, original code) | PASS: attacker holds 250000000 AJNA, fund balance is 0, proposal votes are 100 AJNA and the proposal is executed |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; attacker 0; treasury 250000000 AJNA; no vote recorded |
| `test_patched_holderVotesOwnBalanceAndProposalExecutes` (functionality) | PASS: Bob's 40 votes stay under the threshold; Alice's 60 plus Bob's 40 reach 100 and pay 25 AJNA; a second vote reverts `voted`; a caller with no delegated balance reverts `no votes`; the old selector fails |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed fund. "Go to the fix" stops on the vote for Alice, which reverts because `voteExtraordinary(address,uint256)` is gone.

## How to reproduce

```bash
cd 21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am_exp
forge test -vv
```

`test_exploit_votes_every_holder_and_drains_treasury` asserts the attacker holds 250000000 AJNA, the fund is empty, and both holders' votes were counted. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/21301-extraordinary-proposal-can-be-used-to-steal-extraordinary-am.md
- Trail of Bits report: https://github.com/trailofbits/publications/blob/master/reviews/2023-04-ajnalabs-securityreview.pdf
- Blamed function: `ecosystem-coordination/src/grants/base/ExtraordinaryFunding.sol` `voteExtraordinary` lines 126-131

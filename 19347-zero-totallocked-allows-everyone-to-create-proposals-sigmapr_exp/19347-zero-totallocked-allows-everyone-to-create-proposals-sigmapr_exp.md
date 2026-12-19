# DXdao guild — zero totalLocked lets a stranger pass a paying proposal

> **Vulnerability classes:** vuln/governance/proposal-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19347-zero-totallocked-allows-everyone-to-create-proposals-sigmapr.md -->
<!-- date: 2022-09 -->

## Key info

| | |
|---|---|
| **Protocol** | DXdao ERC20Guild |
| **Finding** | Sigma Prime, AuditVault 19347 |
| **Vulnerable code** | `getVotingPowerForProposalCreation` is `totalLocked / 100` |
| **Harm** | A stranger with no lock passes a proposal that pays 100e18 |
| **Chain** | local synthetic |

## TL;DR

Creation power is `totalLocked / 100`. With nothing locked that value is 0. A stranger whose own lock is also 0 passes `locked >= power` and `createProposal` transfers the guild's 100e18.

The control requires the caller to hold a lock of at least 1 ether and `totalLocked` of at least 1 ether. The stranger is rejected and the 100e18 stays.

## The vulnerable code

```solidity
function getVotingPowerForProposalCreation() public view returns (uint256) {
    return totalLocked / 100;
}

require(locked[msg.sender] >= getVotingPowerForProposalCreation(), "create");
// @> VULN: creation power is zero when nothing is locked, so this pay runs for a stranger.
asset.transfer(to, amount);
```

## Root cause

The minimum is a percentage of the current locked base. A zero base produces a zero minimum. The comparison `0 >= 0` succeeds, so the proposal pays out.

## Preconditions

`totalLocked` is 0. The caller has no lock. The guild holds 100e18. No role is required.

## Attack walkthrough

1. The guild is funded with 100e18. `totalLocked` is 0.
2. Creation power reads as 0.
3. The stranger's lock is 0, which meets that power.
4. `createProposal` transfers 100e18 to the stranger.
5. On the fixed guild the same call reverts because the caller has no 1 ether lock. The guild still holds 100e18.

## Diagrams

```mermaid
flowchart TD
    A["totalLocked is 0 so creation power is 0"] --> B["A stranger with no lock calls createProposal"]
    B --> C["0 is greater than or equal to 0 so the check passes"]
    C --> D["VULN: the proposal transfers 100e18"]
    D --> E["The stranger holds 100e18 and the guild holds 0"]
```

## Impact

A stranger who never locked tokens receives 100e18 from the guild. Every later call with the same zero base can pay again until the guild is empty.

## Remediation

Floor the creation power at a non-zero lock. `totalLocked == 0` must not make `0 >= 0` a passing check.

## Fix

**Reject proposal creation when the locked base is below the minimum.** `createProposal` now requires `totalLocked >= minimumTokensLockedForProposalCreation` before the existing percentage check. The floor in this model is 1 ether. `getVotingPowerForProposalCreation` is still `totalLocked / 100`, `createProposal`'s arguments are unchanged, and `asset`, `totalLocked`, and `locked` keep their slots. This is the tokens check DXdao shipped ([PR #182](https://github.com/DXgovernance/dxdao-contracts/pull/182)).

```diff
     mapping(address => uint256) public locked;
+    // DXdao PR #182. This model has no setConfig, so the floor is the control's 1 ether.
+    uint256 public constant minimumTokensLockedForProposalCreation = 1 ether;

     constructor(Asset _asset) {
         asset = _asset;
     }

     function getVotingPowerForProposalCreation() public view returns (uint256) {
         return totalLocked / 100;
     }

     function createProposal(address to, uint256 amount) external virtual {
+        // FIX: a zero locked base must not pass creation. Same check as DXdao PR #182.
+        require(totalLocked >= minimumTokensLockedForProposalCreation, "ERC20Guild: Not enough tokens locked to create a proposal");
         require(locked[msg.sender] >= getVotingPowerForProposalCreation(), "create");
         _pay(to, amount);
     }
```

**Why it stops the exploit.** The attack still mints 100e18 to the guild while `totalLocked` is 0, reads creation power 0, and calls `createProposal` with an empty lock. The new require runs first: 0 is below 1 ether, so `run()` reverts with `ERC20Guild: Not enough tokens locked to create a proposal`. The mint rolls back, `taken` stays 0, and the stranger's balance stays 0. The old `0 >= 0` comparison never runs.

**Provenance.** DXdao's [PR #182](https://github.com/DXgovernance/dxdao-contracts/pull/182) adds `minimumTokensLockedForProposalCreation` and `minimumMembersForProposalCreation`, both checked at the start of `createProposal`. Sigma Prime called that a partial fix because both values default to 0 until `setConfig`. This model has no members and no `setConfig`, so the patch keeps only the tokens check and uses the control's 1 ether (`GuildFixed.MIN_LOCK`) instead of 0. A zero default would leave this attack working. With a 1 ether floor, any base that passes has creation power of at least 0.01 ether, so a caller with an empty lock also fails the unchanged percentage check. `GuildFixed` is left as the control wrote it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/19347-zero-totallocked-allows-everyone-to-create-proposals-sigmapr.sol](patch/src/test/19347-zero-totallocked-allows-everyone-to-create-proposals-sigmapr.sol);
[test/19347-zero-totallocked-allows-everyone-to-create-proposals-sigmapr_patch.sol](test/19347-zero-totallocked-allows-everyone-to-create-proposals-sigmapr_patch.sol)
runs the same `Exploit` against it.

```bash
cd 19347-zero-totallocked-allows-everyone-to-create-proposals-sigmapr_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_zero_lock_pays_the_stranger_100e18` (control, original code) | PASS: stranger with no lock receives 100e18 and the guild balance goes to 0 |
| `test_control_requires_a_lock` (control, `GuildFixed`) | PASS: the same call is rejected and the guild keeps 100e18 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `ERC20Guild: Not enough tokens locked to create a proposal`; stranger balance 0, guild balance 0 |
| `test_patched_memberWithEnoughLockCanCreateProposal` (functionality) | PASS: a member with a 1e18 lock against a 100e18 base (creation power 1e18) is paid 10e18; a stranger with no lock reverts `create` and receives 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed guild. "Go to the fix" stops on the `totalLocked` minimum check that reverts before the old `0 >= 0` comparison.

## How to reproduce

```bash
cd 19347-zero-totallocked-allows-everyone-to-create-proposals-sigmapr_exp
forge test -vv
```

`test_zero_lock_pays_the_stranger_100e18` asserts the 100e18 payment. `test_control_requires_a_lock` asserts the call reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19347-zero-totallocked-allows-everyone-to-create-proposals-sigmapr.md
- Sigma Prime report: https://github.com/sigp/public-audits/blob/master/dxdao/erc20-guild/review.pdf

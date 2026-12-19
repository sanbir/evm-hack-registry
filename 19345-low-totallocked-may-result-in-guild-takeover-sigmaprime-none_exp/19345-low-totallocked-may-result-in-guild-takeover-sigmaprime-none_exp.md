# DXdao guild — one wei of lock spends the treasury

> **Vulnerability classes:** vuln/governance/proposal-manipulation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19345-low-totallocked-may-result-in-guild-takeover-sigmaprime-none.md -->
<!-- date: 2022-09 -->

## Key info

| | |
|---|---|
| **Protocol** | DXdao ERC20Guild |
| **Finding** | Sigma Prime, AuditVault 19345 |
| **Vulnerable code** | Execution compares the caller's lock with totalLocked and has no floor |
| **Harm** | A 1 wei lock transfers the guild's 100e18 |
| **Chain** | local synthetic |

## TL;DR

Executing a proposal requires the caller's lock to be more than half of `totalLocked`. There is no minimum on `totalLocked`. The attacker locks 1 wei and is the only locker, so that 1 wei is the entire electorate. `execute` transfers the guild's 100e18 to the attacker.

The control requires `totalLocked` of at least 1000e18. The same 1 wei lock reverts and the 100e18 stays in the guild.

## The vulnerable code

```solidity
require(locked[msg.sender] * 2 > totalLocked, "majority");
// @> VULN: execution has no minimum totalLocked, so 1 wei of lock spends the treasury.
asset.transfer(to, amount);
```

## Root cause

Majority is a fraction of whatever is currently locked. When that base is 1 wei, 1 wei is a majority. The transfer does not ask whether the locked base is large enough to represent the guild.

## Preconditions

The guild holds 100e18. Nobody else has a lock, or `totalLocked` has fallen to dust. The attacker locks 1 wei. No admin key is required.

## Attack walkthrough

1. The guild treasury is 100e18.
2. The attacker locks 1 wei. `totalLocked` is 1.
3. `1 * 2 > 1` is true, so the majority check passes.
4. `execute` transfers 100e18 to the attacker.
5. The guild balance is 0.
6. On the fixed guild the same call reverts because `totalLocked` is below 1000e18. The treasury stays 100e18.

## Diagrams

```mermaid
flowchart TD
    A["Guild holds 100e18 and totalLocked is 0"] --> B["Attacker locks 1 wei"]
    B --> C["1 wei is more than half of totalLocked"]
    C --> D["VULN: execute transfers the 100e18"]
    D --> E["Attacker holds 100e18 and the guild holds 0"]
```

## Impact

The attacker receives 100e18 from the guild after locking 1 wei. Any later proposal the same majority can pass will move whatever the guild still holds.

## Remediation

Require `totalLocked` to be at least a configured minimum before a proposal can be created or executed. A 1 wei lock must not be a majority of a dust base.

## Fix

**Reject execution while totalLocked is below 1000 ether.** `execute` still requires the caller to hold more than half of `totalLocked`, and it now also requires `totalLocked >= 1000 ether` before the transfer. Storage layout and the external interface stay as they are. `GuildFixed`, the control contract already in this file, is unchanged.

```diff
    function execute(address to, uint256 amount) external {
        require(locked[msg.sender] * 2 > totalLocked, "majority");
+        require(totalLocked >= 1000 ether, "threshold");
        _move(to, amount);
    }

    function _move(address to, uint256 amount) internal virtual {
-        // @> VULN: execution has no minimum totalLocked, so 1 wei of lock spends the treasury.
        asset.transfer(to, amount);
-        // FIX: require totalLocked >= a real threshold before the transfer.
    }
```

**Why it stops the exploit.** The attacker locks 1 wei and is the only locker, so `locked * 2 > totalLocked` is `2 > 1` and still passes. `totalLocked` is 1, which is below 1000 ether, so `execute` reverts with `threshold` and `asset.transfer` does not run. `Exploit.run()` reverts; the attacker's balance stays 0 and `taken` stays 0. When the 100e18 is already in the guild, that balance stays there and the caller receives 0.

**Provenance.** This is the check DXdao shipped in [PR 182](https://github.com/DXgovernance/dxdao-contracts/pull/182): `createProposal` requires `totalLocked >= minimumTokensLockedForProposalCreation`, plus a separate minimum member count. This Guild has no `createProposal`. The drain in the PoC is `execute` after `lock(1)`, and the attacker is the account that deploys `Guild`. The shipped minimum defaults to 0 and is set by configuration, so a value chosen by that deployer would not stop this run. The patch puts the same `totalLocked` floor on `execute`, hardcoded to 1000 ether, the constant `GuildFixed` already uses. There is no member counter here, so the member-count check is not copied. Sigma Prime recommended a lower bound on `totalLocked`. Once that bound is met, a real majority can still execute.

**Verified with Foundry.** The patched copy is
[patch/src/test/19345-low-totallocked-may-result-in-guild-takeover-sigmaprime-none.sol](patch/src/test/19345-low-totallocked-may-result-in-guild-takeover-sigmaprime-none.sol).
[test/19345-low-totallocked-may-result-in-guild-takeover-sigmaprime-none_patch.sol](test/19345-low-totallocked-may-result-in-guild-takeover-sigmaprime-none_patch.sol)
runs the same `Exploit` against it.

```bash
cd 19345-low-totallocked-may-result-in-guild-takeover-sigmaprime-none_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_one_wei_lock_moves_100e18` (control, original code) | PASS: attacker receives 100e18, `totalLocked` is 1, guild balance is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `threshold`; attacker balance 0, `taken` 0. With 100e18 minted first, the guild keeps 100e18 and the caller receives 0 |
| `test_patched_majorityAboveFloorCanExecute` (functionality) | PASS: a 1000 of 2000 ether minority reverts with `majority` and the 100e18 stays; after one more wei the majority is paid 40 ether and 60 ether stays |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed guild. "Go to the fix" stops on the `totalLocked >= 1000 ether` check that reverts.

## How to reproduce

```bash
cd 19345-low-totallocked-may-result-in-guild-takeover-sigmaprime-none_exp
forge test -vv
```

`test_one_wei_lock_moves_100e18` asserts the 100e18 transfer. `test_control_requires_1000e18_locked` asserts the transfer reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19345-low-totallocked-may-result-in-guild-takeover-sigmaprime-none.md
- Sigma Prime report: https://github.com/sigp/public-audits/blob/master/dxdao/erc20-guild/review.pdf

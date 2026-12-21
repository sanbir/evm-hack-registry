# AgentNftV2.addValidator duplicates a founder and strands their reward

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/logic/reward-calculation

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61822-h-01-lack-of-access-control-in-agentnftv2addvalidator-enable.md -->
<!-- date: 2025-04 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Founder is owed 500 reward tokens and receives 0. Treasury is paid 1000 instead of 500 |
| **Vulnerable contract** | `AgentNftV2._addValidator` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · one block · 2025-04 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Public validator insert, then mint inserts the same address again |

## TL;DR

`addValidator` has no role. Anyone who can see `nextVirtualId` can push the upcoming founder into `_validators` before `mint`. `mint` calls `_addValidator` again and does not notice the address is already present, so the list contains the founder twice.

Reward distribution overwrites that founder's owed balance, so they are still owed one share, but it adds the residual on every list entry. A 1000 token distribution with a half participation rate accounts a 1000 pool instead of 500. The normal pool withdrawal sends all 1000 to the treasury. The founder's claim of 500 then reverts. Without the front-run the same distribution pays 500 to the treasury and 500 to the founder.

## The vulnerable code

```solidity
function addValidator(uint256 virtualId, address validator) public {
    if (isValidator[virtualId][validator]) return;
    _addValidator(virtualId, validator);
    _initValidatorScore(virtualId, validator);
}

function _addValidator(uint256 virtualId, address validator) internal {
    isValidator[virtualId][validator] = true;
    // @> VULN: mint pushes again; addValidator has no role to stop the first insert
    _validators[virtualId].push(validator);
}
```

`validatorPoolRewards += validatorRewards - participationReward` then runs once per list entry.

## Root cause

The public insert and the minter insert both push. The reward loop trusts the list length.

## Preconditions

- The founder address is known before `mint`. It is the application proposer.
- A later reward distribution uses `score / totalProposals = 1/2`, so each entry leaves a 500 residual on a 1000 distribution.

## Attack walkthrough

1. Read `nextVirtualId`. A contract with no minter role calls `addValidator` for the founder.
2. The minter calls `mint`. The list length is 2.
3. `distribute` of 1000 pulls the tokens and sets `validatorPoolRewards` to 1000. The founder is owed 500.
4. `withdrawValidatorPoolRewards` sends 1000 to the treasury.
5. `claim` for the founder reverts. Founder balance is 0. Shortfall is 500.
6. Control: no front-run. List length is 1. Treasury receives 500. Founder receives 500.

## Diagrams

```mermaid
flowchart TD
    Front[Anyone pushes the founder before mint] --> Dup[Mint pushes the same founder again]
    Dup --> Pool[The reward loop adds the 500 residual twice]
    Pool --> Take[Treasury withdraws 1000]
    Take --> Fail[The founder claim of 500 reverts]
    Fail --> Honest[Without the front-run the founder receives 500]
```

## Impact

The founder loses 500 of the 1000 reward tokens. The treasury is overpaid by the same 500. The control split is 500 and 500.

## Remediation

Restrict `addValidator` to the role that is supposed to call it, and do not push an address that is already a validator.

## Fix

**Restrict addValidator to the minter and skip a duplicate insert.** `addValidator` now
requires `msg.sender == minter`, and `_addValidator` returns without pushing when
`isValidator` is already set. Storage layout, the constructor, and the external
interface stay the same: `mint` still inserts the founder internally, and the
minter can still call `addValidator`.

```diff
     function addValidator(uint256 virtualId, address validator) public {
+        require(msg.sender == minter, "minter");
         if (isValidator[virtualId][validator]) return;
         _addValidator(virtualId, validator);
         _initValidatorScore(virtualId, validator);
     }
...
     function _addValidator(uint256 virtualId, address validator) internal {
+        if (isValidator[virtualId][validator]) return;
         isValidator[virtualId][validator] = true;
-        // @> VULN: mint pushes again; addValidator has no role to stop the first insert
+        // FIX: mint's second insert is a no-op when the founder is already listed
         _validators[virtualId].push(validator);
     }
```

**Why it stops the exploit.** The attack's first harmful step is `Attacker.frontRun`,
which calls `addValidator` for the founder on the upcoming virtual id. The caller is
the Attacker contract, not the Exploit that holds `minter`, so `addValidator` reverts
with `minter` before the founder is pushed. `run()` reverts with it: the list stays
empty, the 1000 reward tokens are never pulled, and the founder is not shorted 500.
If the minter itself lists an address first, `_addValidator` no longer appends that
address a second time on `mint`, so the reward loop cannot count the same residual
twice.

**Provenance.** Code4rena H-01 recommends `onlyRole(VALIDATOR_ADMIN_ROLE)` on
`addValidator` ([report](https://code4rena.com/reports/2025-04-virtuals-protocol)).
Virtuals marked the finding informative, and the current `AgentNftV2.sol` still
leaves `addValidator` public because `AgentVeToken.stake()` calls it. The sample
modifier would lock out that intended caller. This reduction has no AccessControl
and no veToken; the Exploit deploys `AgentNftV2` with `minter = address(this)`, so
a constructor-set admin equal to `msg.sender` would still be the Exploit. The patch
reuses the reduction's existing minter check, which the Attacker does not pass, and
makes `_addValidator` idempotent. No caller denylist.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61822-h-01-lack-of-access-control-in-agentnftv2addvalidator-enable.sol](patch/src/test/61822-h-01-lack-of-access-control-in-agentnftv2addvalidator-enable.sol);
[test/61822-h-01-lack-of-access-control-in-agentnftv2addvalidator-enable_patch.sol](test/61822-h-01-lack-of-access-control-in-agentnftv2addvalidator-enable_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: list length 2, pool 1000, treasury 1000, founder 0, shortfall 500 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `minter`; after an honest mint the founder and treasury each receive 500 |
| `test_patched_mintDistributeAndAddValidatorStillWork` (functionality) | PASS: outsider `addValidator` reverts, mint lists the founder once, a repeat insert is a no-op, and a 1000 distribution pays 500 / 500 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `AgentNftV2`. "Go to the fix" stops on the `minter` check in
`addValidator`.

## How to reproduce

```bash
cd evm-hack-registry/61822-h-01-lack-of-access-control-in-agentnftv2addvalidator-enable_exp
forge test -vv
```

## Sources

- [AuditVault finding 61822](https://github.com/Auditware/AuditVault/blob/main/findings/61822-h-01-lack-of-access-control-in-agentnftv2addvalidator-enable.md)
- [Code4rena Virtuals Protocol, April 2025](https://code4rena.com/reports/2025-04-virtuals-protocol)

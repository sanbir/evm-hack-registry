# Virtuals — new validator receives historic voting credit and the full reward

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/incorrect-state-transition · vuln/logic/missing-check

> **Reproduction:** self-contained Foundry PoC with no fork, RPC, or cheatcodes. Full trace: [output.txt](output.txt). Driver: [test/61826-h-05-validatorregistryvalidatorscoregetpastvalidatorscore-al_exp.sol](test/61826-h-05-validatorregistryvalidatorscoregetpastvalidatorscore-al_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61826-h-05-validatorregistryvalidatorscoregetpastvalidatorscore-al.md -->
<!-- date: 2025-04 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/gaming` · `sector/governance` · `sector/nft` · `sector/staking` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · genome: `proposal-manipulation` · `role-bypass` · `reward-accounting`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a validator that cast no vote receives a score equal to all past proposals and takes the complete 100-unit reward. |
| **Protocol** | [Virtuals](https://code4rena.com/reports/2025-04-virtuals-protocol) |
| **Vulnerable code** | `ValidatorRegistry._initValidatorScore` |
| **Finding** | Code4rena Virtuals, 2025-04 · #61826 (H-05) · reporter **YouCrossTheLineAlfie** |
| **Status** | Audit finding; local reduction connects the fabricated score to reward payout. |
| **Compiler** | `^0.8.24` (local reduction) |

## TL;DR

A validator score should count actual engagement. When a validator is initialized, the audited code assigns its base score to the total number of past proposals. That makes a newly added validator appear to have participated in every historical proposal, even with zero votes.

The local PoC creates two historical proposals and gives an active validator one actual vote. It then initializes a new validator, which immediately has score two and receives all 100 reward units despite never voting.

## The vulnerable code

```solidity
_baseValidatorScore[validator][virtualId] = _getMaxScore(virtualId); // @> VULN
```

`_getMaxScore` is the historic proposal count, so this initialization grants credits that the account never earned.

## Root cause

Initialization uses the maximum achievable score as a baseline instead of a neutral baseline. Later reward accounting cannot differentiate a recently registered validator from an account that actually participated in all prior votes.

## Preconditions

- Historic proposals already exist when a validator is added.
- Validator rewards use `validatorScore` or its historical version.
- The new validator can be included in the relevant reward distribution.

## Attack walkthrough

1. Two proposals exist and an incumbent validator votes only once.
2. The attacker registers a fresh validator with no votes.
3. The vulnerable initialization assigns the attacker two base points.
4. The distributor reads a full score and pays the attacker all 100 local reward units.

## Diagrams

```mermaid
flowchart TD
    A[Two historical proposals] --> B[Attacker becomes validator]
    B --> C[Base score set to proposal count]
    C --> D[No votes but score equals 100 percent]
    D --> E[Full reward paid to new validator]
```

## Remediation

Initialize base score to zero. If a score needs to be normalized across epochs, snapshot the relevant start block or epoch and count only participation occurring after registration.

```solidity
_baseValidatorScore[validator][virtualId] = 0;
```

## Fix

**Initialize a new validator's base score to zero.** `_initValidatorScore` now writes
`_baseValidatorScore` as `0` instead of `_getMaxScore(virtualId)`. Storage layout and the
`addValidator` / `validatorScore` interface are unchanged. This is the Code4rena H-05
recommendation ([report](https://code4rena.com/reports/2025-04-virtuals-protocol)):
base `validatorScore` on actual engagement, for example by initializing the score to 0.

```diff
     function _getMaxScore(uint256 virtualId) internal view returns(uint256) { return totalProposals[virtualId]; }
-    function _initValidatorScore(uint256 virtualId,address validator) internal { _baseValidatorScore[validator][virtualId] = _getMaxScore(virtualId); // @> VULN: new validators inherit every historical proposal as engagement
+    function _initValidatorScore(uint256 virtualId,address validator) internal { _baseValidatorScore[validator][virtualId] = 0; // FIX: base score starts at zero; only actual votes count
         // FIX: initialize the base score to zero and account only for actual votes.
     }
```

**Why it stops the exploit.** After two proposals and one incumbent vote, `run()` still
registers the new validator. The patched initializer stores base score 0, so
`validatorScore` returns 0 rather than 2. `distributor.pay` would mint
`(100 * 0) / 2 = 0`, then `run()` hits
`require(activeScore==1 && freeRiderScore==2,"score mismatch")` and reverts. The new
validator keeps 0 reward units. An honest validator who records a vote still scores 1
and is paid 50 of the 100-unit reward.

**Provenance.** Code4rena finding H-05 recommended initializing the base score to 0 and
counting only engagement after registration. The contest
`ValidatorRegistry._initValidatorScore` and the later
`Virtual-Protocol/protocol-contracts` copy still assign `_getMaxScore(virtualId)`, so
this patch follows the audit recommendation rather than a shipped protocol commit.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61826-h-05-validatorregistryvalidatorscoregetpastvalidatorscore-al.sol](patch/src/test/61826-h-05-validatorregistryvalidatorscoregetpastvalidatorscore-al.sol);
[test/61826-h-05-validatorregistryvalidatorscoregetpastvalidatorscore-al_patch.sol](test/61826-h-05-validatorregistryvalidatorscoregetpastvalidatorscore-al_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_newValidatorGetsFullRewardWithoutVoting` (control, original code) | PASS: active score 1, new validator score 2, new validator paid 100 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `score mismatch`; new validator score 0, reward 0 |
| `test_patched_votesAndRewardsStillWork` (functionality) | PASS: late validator starts at 0; one recorded vote raises the score to 1 and pays 50 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on `_initValidatorScore` writing
base score 0.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/61826-h-05-validatorregistryvalidatorscoregetpastvalidatorscore-al_exp
forge test -vvv
```

## Sources

- [AuditVault finding #61826](https://github.com/Auditware/AuditVault/blob/main/findings/61826-h-05-validatorregistryvalidatorscoregetpastvalidatorscore-al.md)
- [Code4rena Virtuals report](https://code4rena.com/reports/2025-04-virtuals-protocol)

*Reference: Code4rena Virtuals finding H-05, curated by AuditVault.*

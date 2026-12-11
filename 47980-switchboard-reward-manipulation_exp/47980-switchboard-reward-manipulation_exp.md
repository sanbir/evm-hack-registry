# Switchboard reward manipulation — AuditVault 47980

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/47980.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/access-control/missing-modifier

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 47980 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/47980-switchboard-reward-manipulation.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

Reward accounting remains writable after an enclave update and has no authorized caller check.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/47980-switchboard-reward-manipulation.sol](test/47980-switchboard-reward-manipulation.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

## Root cause

The vulnerable operation omits the validation or state update required by the report, so the resulting state no longer matches the intended invariant.

## Preconditions

The affected entry point is deployed and reachable; no privileged role is needed in this reduced reproduction.

## Attack walkthrough

1. Deploy the reduced victim from `Exploit`.
2. Execute the reported call sequence.
3. Assert the resulting state mismatch in `test_exploit`.

## Diagrams

```mermaid
flowchart TD
    A[Attacker] --> B[Vulnerable entry point]
    B --> C[Missing check or state update]
    C --> D[Incorrect state / denial of service]
```

## Remediation

Validate caller-controlled inputs and perform the accounting/state transition atomically before any external effect. Add a regression test for the reported invariant.

## Fix

**Refuse a reward larger than the enclave's funded balance.** `updateEnclave()` now records the
ETH it is funded with in a new `enclaveBalance` variable (appended after the existing ones), and
`addReward()` reverts when the reward would exceed that balance. Nothing else changes; the
interface only gains the `enclaveBalance` getter and `updateEnclave()` now accepts ETH.

```diff
 contract Vulnerable {
-    uint256 public rewards; bool public enclaveUpdated; function updateEnclave() external { enclaveUpdated = true; } function addReward(uint256 amount) external { rewards += amount; }
+    uint256 public rewards; bool public enclaveUpdated; uint256 public enclaveBalance; function updateEnclave() external payable { enclaveUpdated = true; enclaveBalance += msg.value; } function addReward(uint256 amount) external { require(rewards + amount <= enclaveBalance, "reward exceeds enclave balance"); rewards += amount; }
 }
```

**Why it stops the exploit.** The attack updates the enclave without sending any ETH (in the
report, while the queue reward is 0) and then raises the reward to 1000. With the fix the
enclave's balance is 0, so `addReward(1000)` reverts with `reward exceeds enclave balance`; the
revert rolls back the whole `attack()`, `rewards` stays 0 and the exploit records no success. A
reward up to what the enclave was actually funded with is still accepted.

**Provenance.** OtterSec's remediation for this finding is to prevent reward payouts in
`failEnclave` and `validateEnclave` when the reward amount is larger than the enclave balance;
the report says it was fixed in commits `a58f237` and `a937a28`
([AuditVault finding 47980](https://github.com/Auditware/AuditVault/blob/main/findings/47980.md)).
Those commits are not in Switchboard's public GitHub repositories, so the shipped diff could not
be checked; the patch implements the recommendation. The reduced model has no queue, no payout
and no enclave balance: `rewards` stands for the reward a verifier would be paid and
`updateEnclave()` for the step that funds the enclave. The patch therefore adds the enclave
balance the recommendation compares against and applies the same comparison where the model's
reward grows, rather than at a payout the model does not have.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/47980-switchboard-reward-manipulation.sol](patch/src/test/47980-switchboard-reward-manipulation.sol);
[test/47980-switchboard-reward-manipulation_patch.sol](test/47980-switchboard-reward-manipulation_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the unfunded enclave's reward is raised to 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `reward exceeds enclave balance`; `rewards` stays 0, `enclaveUpdated` false |
| `test_patched_fundedRewardStillWorks` (functionality) | PASS: an enclave funded with 1000 wei takes rewards of 600 + 400 = 1000; a further 1 is refused |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `bug.addReward(1000)` call that
now comes back reverted.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/47980.md
- Original report: https://switchboard.xyz/
- Synthetic reduction: test/47980-switchboard-reward-manipulation.sol (local reduction)

*Reference: [AuditVault finding 47980](https://github.com/Auditware/AuditVault/blob/main/findings/47980.md)*

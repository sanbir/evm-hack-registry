# Resolv self-transfer reward theft — AuditVault 61872

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61872.md -->
<!-- date: 2025-07 -->

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/state-update

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 61872 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/61872-resolv-self-transfer-rewards.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

Self-transfers credit both sender and recipient reward paths, doubling the reward.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/61872-resolv-self-transfer-rewards.sol](test/61872-resolv-self-transfer-rewards.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Skip reward credits when a transfer's sender and recipient are the same.** `transfer` now updates `rewards` only when `msg.sender != to`. Storage layout and the external interface stay the same.

This is the check Resolv shipped in the deployed `ResolvStakingV2` ([verified source](https://etherscan.io/address/0xd1062547981471b821755c13cafa0f13d099705a#code)): `_update` runs the sender and receiver `checkpoint` calls only when `_from != address(0) && _to != address(0) && _from != _to`. The ERC-20 balance move still happens on a self-transfer.

```diff
 contract Vulnerable {
-    mapping(address => uint256) public rewards; function transfer(address to, uint256 amount) external { rewards[msg.sender] += amount; rewards[to] += amount; }
+    mapping(address => uint256) public rewards; function transfer(address to, uint256 amount) external { if (msg.sender != to) { rewards[msg.sender] += amount; rewards[to] += amount; } }
 }
```

**Why it stops the exploit.** `attack()` still calls `transfer(address(this), 1)`. On the original code that credited `rewards[msg.sender]` and `rewards[to]` for the same address, so `rewards` became 2 and `success` was true. The patched `transfer` skips both credits, `rewards(address(this))` stays 0, `success` stays false, and the run records 0 ETH profit. A transfer to a different address still credits both sides.

**Provenance.** Pashov C-01 recommended `require(_from != _to)`. MixBytes recommended skipping the logic when `_from == _to` and recorded the issue as fixed in commit `2f71574` of `resolv-im/resolv-contracts` (the GitHub repo is private). The deployed implementation follows the skip: checkpoints are omitted on a self-transfer, and the transfer itself is not reverted. This reduction's `transfer` only models those reward credits, so the patch applies the same skip here.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61872-resolv-self-transfer-rewards.sol](patch/src/test/61872-resolv-self-transfer-rewards.sol); [test/61872-resolv-self-transfer-rewards_patch.sol](test/61872-resolv-self-transfer-rewards_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: self-transfer sets `rewards` to 2 and `success` is true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `success` is false; `rewards(address(exploit))` stays 0 |
| `test_patched_transferToOtherStillCreditsBoth` (honest transfers) | PASS: alice→bob of 5 credits both with 5; alice self-transfer leaves those credits; bob→alice of 3 raises both to 8 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `transfer`. The changed line is line 7 of the same file, the `if (msg.sender != to)` guard in `Vulnerable.transfer` (marked in the Source pane). `Vulnerable` is created by the exploit's constructor and has no source view of its own, so "Go to the fix" stops on the executed `attack()` call to `transfer(address(this), 1)`, where that guard skips both credits and the reward is no longer doubled.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61872.md
- Original report: https://github.com/pashov/audits/blob/master/team/md/Resolv-security-review_2025-07-25.md
- Synthetic reduction: test/61872-resolv-self-transfer-rewards.sol (local reduction)

*Reference: [AuditVault finding 61872](https://github.com/Auditware/AuditVault/blob/main/findings/61872.md)*

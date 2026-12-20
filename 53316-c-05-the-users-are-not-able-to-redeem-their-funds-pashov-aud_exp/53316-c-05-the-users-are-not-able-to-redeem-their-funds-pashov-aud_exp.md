# OmoVault — topOff only accepts agent id 0, so users cannot redeem

> **Vulnerability classes:** vuln/access-control/broken-logic · vuln/dos/frozen-funds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/53316-c-05-the-users-are-not-able-to-redeem-their-funds-pashov-aud.md -->
<!-- date: 2025-01 -->

## Key info

| | |
|---|---|
| **Protocol** | OmoVault |
| **Finding** | Pashov Audit Group C-05, AuditVault 53316 |
| **Vulnerable code** | `OmoVault.topOff` checks `agents(0)` |
| **Harm** | Redeem reverts and 1000 AST stays in the vault. Agent id 1 pays 1000 on the control vault. |
| **Chain** | local synthetic |

## TL;DR

Dynamic accounts store agents under an id. `topOff` requires `agents(0) == msg.sender`. Id 0 is never registered, so the agent stored at id 1 cannot redeem. 1000 AST deposited in the vault stays there. A vault that checks the id the caller passes pays that 1000 to the same agent.

## The vulnerable code

```solidity
OmoAgent agent = OmoAgent(payable(userAccount));
// @> VULN: only agent id 0 is checked, and that id was never registered
require(agent.agents(0) == msg.sender, "UNAUTHORIZED_AGENT");
```

The finding's recommendation is to pass the agent id instead of the constant 0.

## Root cause

The authorization read is hardcoded to slot 0 of the agent mapping. Registration uses a non-zero id. No caller can satisfy the check, so the transfer under it never runs.

## Preconditions

The account has an agent at id 1 and nothing at id 0. The vault holds the user's assets. The caller is that registered agent.

## Attack walkthrough

1. `agents(0)` is the zero address. `agents(1)` is the caller.
2. 1000 AST is transferred into the vault.
3. `topOff` reverts `UNAUTHORIZED_AGENT`. The vault balance is still 1000.
4. The control vault is called with id 1 and transfers 1000 AST to the agent.

## Diagrams

```mermaid
flowchart TD
    A["Agent is registered at id 1"] --> B["Vault holds 1000 AST"]
    B --> C["VULN: topOff requires agents of 0"]
    C --> D["Call reverts and 1000 stays"]
    D --> E["Control with id 1 pays 1000"]
```

## Impact

Users cannot redeem through `topOff`. The 1000 AST in the vulnerable vault remains after the registered agent calls it. The same agent, checked at id 1, is paid 1000 from the control vault.

## Remediation

Pass the account's agent id into the check: `require(agent.agents(agentId) == msg.sender)`.

## Fix

**Check the agent id the caller passes, not the unused id 0.** `topOff` now requires `agent.agents(agentId) == msg.sender`. Storage layout and the `topOff(address,uint256)` interface are unchanged. The control vault's `useRealId` path is left as it was.

```diff
         if (!useRealId) {
-            // @> VULN: only agent id 0 is checked, and that id was never registered
-            require(agent.agents(0) == msg.sender, "UNAUTHORIZED_AGENT");
+            // FIX: check the agent id the caller passed, not the unused id 0
+            require(agent.agents(agentId) == msg.sender, "UNAUTHORIZED_AGENT");
         } else {
```

**Why it stops the exploit.** The registered agent is stored at id 1 and calls `topOff(account, 1)`. The patched check reads `agents(1)`, which is that caller, so the require succeeds and the vault transfers its 1000 AST. The PoC's `run()` treats a successful redeem as `revert("redeemed")`, so the whole call is rolled back and the 1000 AST is not left stuck in the vault.

**Provenance.** Pashov C-05 recommends passing the agent ID instead of the zero value ([report](https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md)). The PDF marks C-05 Resolved against fixes commit `d2e1c2fb65d30591b41fd83771218f1445d1a8ef`, but `omo-protocol/omo-mvp` is not public, so the shipped `topOff` body could not be read. This patch applies the finding's recommendation to the reduction.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/53316-c-05-the-users-are-not-able-to-redeem-their-funds-pashov-aud.sol](patch/src/test/53316-c-05-the-users-are-not-able-to-redeem-their-funds-pashov-aud.sol); [test/53316-c-05-the-users-are-not-able-to-redeem-their-funds-pashov-aud_patch.sol](test/53316-c-05-the-users-are-not-able-to-redeem-their-funds-pashov-aud_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_agent_zero_blocks_redeem` (control, original code) | PASS: redeem reverts, 1000 AST stays in the vault, control vault pays 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `redeemed`; after the rollback the vault holds 0 |
| `test_patched_registeredAgentCanRedeem` (vault still works) | PASS: agent id 1 is paid 1000 AST; a stranger and a call with id 0 revert `UNAUTHORIZED_AGENT` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed vault. "Go to the fix" stops on the `agents(agentId)` check that now lets the registered agent through.

## How to reproduce

```bash
cd 53316-c-05-the-users-are-not-able-to-redeem-their-funds-pashov-aud_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/53316-c-05-the-users-are-not-able-to-redeem-their-funds-pashov-aud.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/Omo-security-review_2025-01-25.md

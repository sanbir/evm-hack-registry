# Virtuals — stale `promptMulti` cache burns and misroutes user payments

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/logic/state-update · vuln/logic/missing-check

> **Reproduction:** self-contained Foundry PoC with no fork, RPC, or cheatcodes. Full trace: [output.txt](output.txt). Driver: [test/61827-h-06-missing-prevagentidupdate-in-promptmulti-function-may-c_exp.sol](test/61827-h-06-missing-prevagentidupdate-in-promptmulti-function-may-c_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61827-h-06-missing-prevagentidupdate-in-promptmulti-function-may-c.md -->
<!-- date: 2025-04 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/gaming` · `platform/code4rena` · `has/github` · `has/poc` · `severity/high` · `precondition/uninitialized` · genome: `lockup` · `permanent` · `data/uninitialized`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a supplied batch can burn 10 payment units at `address(0)` and send another 30 units to a stale agent account. |
| **Protocol** | [Virtuals](https://code4rena.com/reports/2025-04-virtuals-protocol) |
| **Vulnerable code** | `AgentInference.promptMulti` |
| **Finding** | Code4rena Virtuals, 2025-04 · #61827 (H-06) · reporter **sergei2340** |
| **Status** | Audit finding; local reduction preserves the cache invariant failure. |
| **Compiler** | `^0.8.24` (local reduction) |

## TL;DR

`promptMulti` tries to cache an agent token-bound account for consecutive identical agent IDs. It loads an address when the ID changes, but never assigns the new ID to `prevAgentId`. A first ID of zero therefore pays the zero address; a later zero can reuse a stale account loaded for a different ID.

The local batch `[0, 1, 0]` with amounts `[10, 20, 30]` burns the first payment, then sends the third payment to agent 1’s account. The PoC asserts the zero-address loss and the unintended 50-unit balance at agent 1’s vault.

## The vulnerable code

```solidity
if (prevAgentId != agentId) {
    agentTba = agentNft.getTBA(agentId);
    // @> VULN: missing `prevAgentId = agentId;`
}
token.transferFrom(msg.sender, agentTba, amount);
```

The cache key and cached value no longer describe the same entry after the first iteration.

## Root cause

The loop mutates the cached address but fails to update the corresponding cached identifier. The branch condition is then evaluated against an obsolete value, allowing uninitialized or stale recipient addresses to be used for transfers.

## Preconditions

- A caller can provide at least two agent IDs and payment amounts.
- The array contains zero first, or repeats an earlier ID after a different ID.
- The caller has approved the payment token.

## Attack walkthrough

1. The caller submits IDs `[0, 1, 0]` and amounts `[10, 20, 30]`.
2. The zero ID does not trigger an address load, so 10 units go to `address(0)`.
3. Agent 1 loads its vault and receives 20 units.
4. The cache key remains zero; the final zero ID sends 30 more units to agent 1.

## Diagrams

```mermaid
flowchart TD
    A[Batch 0, 1, 0] --> B[ID 0 keeps zero TBA]
    B --> C[10 units burned]
    C --> D[ID 1 loads agent 1 TBA]
    D --> E[prevAgentId remains zero]
    E --> F[Final ID 0 sends 30 to stale agent 1 TBA]
```

## Remediation

Update the key whenever the cached address is loaded, and explicitly initialize the first iteration or reject sentinel ID zero if it is not a valid agent:

```solidity
if (prevAgentId != agentId) {
    agentTba = agentNft.getTBA(agentId);
    prevAgentId = agentId;
}
```

## Fix

**Update the promptMulti cache key after each TBA load.** `promptMulti` now starts
`prevAgentId` at `type(uint256).max`, writes `prevAgentId = agentId` after loading a TBA,
and rejects a zero TBA. Storage layout and the external interface are unchanged.

```diff
-        uint256 prevAgentId=0; address agentTba=address(0);
+        uint256 prevAgentId=type(uint256).max; address agentTba=address(0);
         for(uint256 i;i<agentIds.length;i++) { uint256 agentId=agentIds[i];
-            if(prevAgentId!=agentId) { agentTba=agentNft.tba(agentId); }
-            token.transferFrom(sender,agentTba,amounts[i]); // @> VULN: prevAgentId is never updated, so ID 0 burns and recurring IDs use stale TBA
-            // FIX: prevAgentId = agentId; after loading agentTba, and require agentTba != address(0).
+            if(prevAgentId!=agentId) { agentTba=agentNft.tba(agentId); require(agentTba!=address(0),"Invalid agent TBA"); prevAgentId=agentId; }
+            token.transferFrom(sender,agentTba,amounts[i]);
+            // FIX: prevAgentId starts at type(uint256).max, is updated after each TBA load, and a zero TBA is rejected.
```

**Why it stops the exploit.** The batch `[0, 1, 0]` with amounts `[10, 20, 30]` used to skip
the first load because `prevAgentId` started at 0, pay 10 units to `address(0)`, then send
the last 30 to agent 1's stale TBA. With the fix the first ID 0 loads vault0, ID 1 loads
vault1, and the last ID 0 reloads vault0. The run then checks `burned==10`, sees 0 at
`address(0)`, and reverts with `first payment not burned`. The revert rolls the batch back:
the payer still holds 60, and vault0, vault1 and `address(0)` stay at 0.

**Provenance.** This is the Code4rena H-06 recommendation
([report](https://code4rena.com/reports/2025-04-virtuals-protocol)): initialize `prevAgentId`
to `type(uint256).max`, assign it after the TBA load, and require a non-zero TBA. Virtuals
marked the finding informative; no shipped fix commit was found. The recommendation's
unrelated `require(amounts[i] > 0)` is omitted. The Remediation sample above only assigns
`prevAgentId` and keeps the zero initializer, which would still skip the first load when
`agentId` is 0.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61827-h-06-missing-prevagentidupdate-in-promptmulti-function-may-c.sol](patch/src/test/61827-h-06-missing-prevagentidupdate-in-promptmulti-function-may-c.sol);
[test/61827-h-06-missing-prevagentidupdate-in-promptmulti-function-may-c_patch.sol](test/61827-h-06-missing-prevagentidupdate-in-promptmulti-function-may-c_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_promptMultiBurnsAndMisdirectsPayments` (control, original code) | PASS: 10 units at `address(0)`, 50 units at agent 1's vault, agent 0 unpaid |
| `test_patched_exploitBlocked` (same batch, patched code) | PASS: `run()` reverts with `first payment not burned`; payer keeps 60, nothing burned or misdirected |
| `test_patched_promptMultiPaysEachAgent` (functionality) | PASS: IDs `[0, 1, 1, 0]` pay vault0 40 and vault1 50; `address(0)` stays 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same batch against the fixed `promptMulti`. "Go to the fix" stops on the first TBA load that
now runs for agent ID 0.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/61827-h-06-missing-prevagentidupdate-in-promptmulti-function-may-c_exp
forge test -vvv
```

## Sources

- [AuditVault finding #61827](https://github.com/Auditware/AuditVault/blob/main/findings/61827-h-06-missing-prevagentidupdate-in-promptmulti-function-may-c.md)
- [Code4rena Virtuals report](https://code4rena.com/reports/2025-04-virtuals-protocol)

*Reference: Code4rena Virtuals finding H-06, curated by AuditVault.*

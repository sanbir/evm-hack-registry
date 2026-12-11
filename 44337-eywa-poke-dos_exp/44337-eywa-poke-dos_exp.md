# EYWA EscrowVoteManager poke DoS — AuditVault 44337

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44337.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/access-control/missing-owner-check · vuln/dos/griefing

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 44337 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/44337-eywa-poke-dos.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

poke accepts a token ID owned by another account and lets an untrusted caller poison vote state.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/44337-eywa-poke-dos.sol](test/44337-eywa-poke-dos.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Let only the token's owner poke its votes.** `poke(id)` now starts with
`require(owner[id] == msg.sender, ...)`; the rest of the function, the storage layout and the
interface are unchanged.

```diff
 contract Vulnerable {
-    mapping(uint256 => address) public owner; bool public blocked; constructor() { owner[1] = address(1); } function poke(uint256 id) external { if (owner[id] != msg.sender) blocked = true; }
+    mapping(uint256 => address) public owner; bool public blocked; constructor() { owner[1] = address(1); } function poke(uint256 id) external { require(owner[id] == msg.sender, "poke: caller is not the token owner"); if (owner[id] != msg.sender) blocked = true; }
 }
```

**Why it stops the exploit.** The attack is a single `bug.poke(1)` from a contract that does not
own token 1 (it belongs to `address(1)`). With the fix that call reverts with
`poke: caller is not the token owner` before any vote state is written, so `blocked` stays
`false` and the exploit records no success. The owner of a token can still poke it.

**Provenance.** MixBytes recommended restricting `EscrowVoteManagerV1.poke()` to the owner of the
`tokenId` ([report](https://github.com/mixbytes/audits_public/blob/master/EYWA/DAO/README.md#3-protocol-dos-via-escrowvotemanagerv1poke)).
The report marks the finding as fixed in commit `39fba4b` of EYWA's GitLab repository, which is
not publicly readable, so the shipped diff could not be checked; the patch implements the
recommendation. In the real contracts the check would go through `EscrowManager`'s ownership
(or approval) of the veNFT; the reduced model keeps ownership in its own `owner` mapping, so the
check reads that.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44337-eywa-poke-dos.sol](patch/src/test/44337-eywa-poke-dos.sol);
[test/44337-eywa-poke-dos_patch.sol](test/44337-eywa-poke-dos_patch.sol) runs the same `Exploit`
against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the foreign `poke(1)` sets `blocked = true` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `poke: caller is not the token owner`; `blocked` stays `false` |
| `test_patched_ownerCanStillPoke` (functionality) | PASS: `address(1)` pokes its own token 1; `blocked` stays `false` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `bug.poke(1)` call that now
reverts.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/44337.md
- Original report: https://github.com/mixbytes/audits_public/blob/master/EYWA/DAO/README.md#3-protocol-dos-via-escrowvotemanagerv1poke
- Synthetic reduction: test/44337-eywa-poke-dos.sol (local reduction)

*Reference: [AuditVault finding 44337](https://github.com/Auditware/AuditVault/blob/main/findings/44337.md)*

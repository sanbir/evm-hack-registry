# Abacus tokenMapping inconsistency — AuditVault 48698

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/48698.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/logic/missing-validation · vuln/logic/incorrect-state-transition

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 48698 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/48698-abacus-token-mapping.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

The registration path writes tokenMapping but updates a different existence key, so lookups disagree.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/48698-abacus-token-mapping.sol](test/48698-abacus-token-mapping.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Mark the registered id as existing under the same key the token is stored under.** `register`
now sets `exists[id]` instead of `exists[1]`, so the existence flag is written under the same key
that `tokenMapping` uses and that `isMapped` reads. Nothing else changes: same storage layout, same
function signatures, same line.

```diff
 contract Vulnerable {
-    mapping(uint256 => address) public tokenMapping; mapping(uint256 => bool) public exists; function register(uint256 id, address token) external { tokenMapping[id] = token; exists[1] = true; } function isMapped(uint256 id) external view returns (bool) { return exists[id]; }
+    mapping(uint256 => address) public tokenMapping; mapping(uint256 => bool) public exists; function register(uint256 id, address token) external { tokenMapping[id] = token; exists[id] = true; } function isMapped(uint256 id) external view returns (bool) { return exists[id]; }
 }
```

**Why it stops the exploit.** The attack registers token `0xBEEF` under id 7 and then asks whether
id 7 is mapped. On the original code the write path flags key 1 while the lookup reads key 7, so
`isMapped(7)` returns false for an id that holds a token and `success` becomes true. With the fix
both paths use key 7: `isMapped(7)` returns true, `exists(1)` stays false and `success` stays
false. In Abacus the same split let `getHeldTokenExistence` keep returning true for an NFT that
`remove` had already cleared (under the reversed key), so its owner could sign and remove it
repeatedly until `nftRemoved == nftsInPool` closed the pool.

**Provenance.** OtterSec's report recommends one consistent key encoding for every read and write
of `tokenMapping`, and its Patch note says Abacus shipped that: `(nft << 95 | id)` in all places,
fixed in commit `c48c3cb` ([AuditVault finding 48698](https://github.com/Auditware/AuditVault/blob/main/findings/48698.md)).
The commit itself could not be inspected: the finding links no public repository. The reduced
model has a single key, `id`, with the write path using the constant `1` instead, so the shipped
fix reduces to writing under `id`. The report's second recommendation (update `tokenMapping` only
after `Factory.updateNftInUse`) has no counterpart in this model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/48698-abacus-token-mapping.sol](patch/src/test/48698-abacus-token-mapping.sol);
[test/48698-abacus-token-mapping_patch.sol](test/48698-abacus-token-mapping_patch.sol) runs the
same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: after `register(7, 0xBEEF)`, `isMapped(7)` is false and `success` is true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `tokenMapping(7)` is `0xBEEF`, `isMapped(7)` is true, `exists(1)` is false, `success` is false |
| `test_patched_registerAndLookupAgree` (functionality) | PASS: ids 1 and 42 are reported as mapped with their tokens, unregistered id 7 stays unmapped, re-registering id 42 updates only its token |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the `bug.register(7, ...)` call
in `attack()`, which now flags id 7 itself.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/48698.md
- Original report: https://abacus.wtf/
- Synthetic reduction: test/48698-abacus-token-mapping.sol (local reduction)

*Reference: [AuditVault finding 48698](https://github.com/Auditware/AuditVault/blob/main/findings/48698.md)*

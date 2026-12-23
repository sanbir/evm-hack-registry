# IPSeed tokenId reconfiguration drain — AuditVault 31585

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31585.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/access-control/missing-owner-check · vuln/logic/state-update

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 31585 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/31585-catalyst-tokenid-reconfiguration.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

A caller can reconfigure tokenId and withdraw ETH belonging to the previously configured asset.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/31585-catalyst-tokenid-reconfiguration.sol](test/31585-catalyst-tokenid-reconfiguration.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Refuse to re-configure a tokenId once it is set.** `configure(id)` now starts with
`require(id != 0, ...)` and `require(tokenId == 0, ...)`, so the first non-empty configuration is
final. `fund` and `withdraw`, the storage layout and the interface are unchanged.

```diff
 contract Vulnerable {
-    uint256 public tokenId; mapping(uint256 => uint256) public ethByToken; function configure(uint256 id) external { tokenId = id; } function fund(uint256 amount) external { ethByToken[tokenId] += amount; } function withdraw() external returns (uint256) { uint256 amount = ethByToken[tokenId]; ethByToken[tokenId] = 0; return amount; }
+    uint256 public tokenId; mapping(uint256 => uint256) public ethByToken; function configure(uint256 id) external { require(id != 0, "configure: empty tokenId"); require(tokenId == 0, "configure: tokenId already configured"); tokenId = id; } function fund(uint256 amount) external { ethByToken[tokenId] += amount; } function withdraw() external returns (uint256) { uint256 amount = ethByToken[tokenId]; ethByToken[tokenId] = 0; return amount; }
 }
```

**Why it stops the exploit.** The attack configures token 1, funds it with 100, configures it a
second time and then withdraws. With the fix the second `configure(1)` reverts with
`configure: tokenId already configured`, which rolls back the whole `attack()`: `withdraw()` is
never reached, `tokenId` stays 0, token 1 holds nothing and `success` stays `false`. A token can
still be configured once, funded and withdrawn.

**Provenance.** Pashov Audit Group recommended disallowing re-configuration of a `tokenId` in
`IPSeed.spawn()`, for example by requiring a non-empty `projectId`
([report, C-01](https://github.com/pashov/audits/blob/master/team/md/Catalyst-security-review.md)).
`spawn()` already reverts with `TokenAlreadyExists` once the stored `projectId` is non-empty, so
requiring it to be non-empty makes the first spawn final. The report lists a fixes commit
(`0dc2ee33`) in `moleculeprotocol/desci-ecosystem`, but that repository is not public, so the
shipped diff could not be checked; the patch implements the recommendation. In the reduced model
the configured `tokenId` plays the role of the `projectId` marker (0 means "not configured"), so
the patch requires a non-zero id and rejects `configure` once a `tokenId` is set. The model is a
strong simplification: the exploit withdraws the 100 units it booked itself, so it shows that
re-configuration is possible rather than the curve-price drain of the real `IPSeed`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31585-catalyst-tokenid-reconfiguration.sol](patch/src/test/31585-catalyst-tokenid-reconfiguration.sol);
[test/31585-catalyst-tokenid-reconfiguration_patch.sol](test/31585-catalyst-tokenid-reconfiguration_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the second `configure(1)` is accepted and `withdraw()` returns 100, so `success` is `true` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `configure: tokenId already configured`; `tokenId` stays 0, token 1 holds 0, `success` stays `false` |
| `test_patched_configureOnceFundWithdrawStillWorks` (functionality) | PASS: `configure(0)` is rejected; token 7 is configured once, funded with 100 and withdrawn (100); a later `configure(8)` reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" opens the patched `Vulnerable` source on the
`require(tokenId == 0, ...)` in `configure`, where the second `configure(1)` reverts.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/31585.md
- Original report: https://github.com/pashov/audits/blob/master/team/md/Catalyst-security-review.md
- Synthetic reduction: test/31585-catalyst-tokenid-reconfiguration.sol (local reduction)

*Reference: [AuditVault finding 31585](https://github.com/Auditware/AuditVault/blob/main/findings/31585.md)*

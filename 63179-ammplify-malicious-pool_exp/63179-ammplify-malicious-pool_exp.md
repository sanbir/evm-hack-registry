# Ammplify malicious pool address — AuditVault 63179

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63179.md -->
<!-- date: 2025-09 -->

> **Vulnerability classes:** vuln/input-validation/missing · vuln/access-control/missing-auth

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 63179 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/63179-ammplify-malicious-pool.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

newMaker accepts an attacker-controlled pool and transfers protocol token accounting to it.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/63179-ammplify-malicious-pool.sol](test/63179-ammplify-malicious-pool.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Accept only pools deployed by the Uniswap V3 factory in newMaker.** `newMaker` now starts with
`require(factory.isPool(candidate), "UnrecognizedPool")`: the pool must be one the Uniswap V3
factory deployed before it is recorded and handed the protocol's token accounting. The factory is
modelled by a small permissionless `UniV3FactoryModel` (anyone can create a pool) appended to the
file, and `Vulnerable` keeps it in a new immutable declared after its existing state; the
`newMaker(address)` interface and the `Exploit` are unchanged. This is the fix Ammplify shipped
([AmmplifyPublic commit 16626fc](https://github.com/itos-finance/AmmplifyPublic/commit/16626fcb0b8f340293dfd6d924e06ea9d77fda5d),
merged as PR #43 "566-ValidatePool"), reduced to this model.

```diff
 contract Vulnerable {
-    address public pool; uint256 public protocolTokens = 1000; function newMaker(address candidate) external { pool = candidate; protocolTokens = 0; }
+    address public pool; uint256 public protocolTokens = 1000; UniV3FactoryModel public immutable factory = new UniV3FactoryModel(); function newMaker(address candidate) external { require(factory.isPool(candidate), "UnrecognizedPool"); pool = candidate; protocolTokens = 0; }
 }
 
+// FIX: reduced stand-in for the Uniswap V3 factory that the shipped fix queries. Anyone can create a
+// pool; only addresses the factory itself deployed count as pools.
+contract UniV3FactoryModel {
+    mapping(address => bool) public isPool;
+
+    function createPool() external returns (address pool) {
+        pool = address(new UniV3PoolModel());
+        isPool[pool] = true;
+    }
+}
+
+contract UniV3PoolModel {}
```

**Why it stops the exploit.** The attack names its own address 0xBEEF as the pool (in the report,
a malicious contract that later asks the mint callback for the protocol's whole balance). The
factory never deployed 0xBEEF, so `newMaker` reverts with `UnrecognizedPool`: `attack()` is rolled
back, no pool is recorded and `protocolTokens` stays 1000. A contract with the same code as a pool
but not deployed by this factory, or a pool from another factory, is refused the same way; a pool
anyone creates through the factory is accepted.

**Provenance.** The Sherlock finding
([issue #566](https://github.com/sherlock-audit/2025-09-ammplify-judging/issues/566)) recommends
verifying that the pool was created by the Uniswap V3 factory, and Sherlock lists the fix as
itos-finance/Ammplify PR #43. That repository is private; its public mirror AmmplifyPublic holds the
merge and commit 16626fc, in which the diamond's constructor stores the factory address and
`MakerFacet.newMaker` / `TakerFacet.newTaker` call `PoolValidation.validate`, which requires
`IUniswapV3Factory(factory).getPool(token0, token1, fee) == poolAddr` (custom error
`UnrecognizedPool`). The reduced model has no tokens or fee tiers, so the lookup becomes "the factory
deployed this address", and a require string stands for the custom error. The PoC deploys
`Vulnerable` without constructor arguments, so the patched contract creates its stand-in factory
itself; that factory has no owner, so deploying `Vulnerable` gives the attacker no way to register
0xBEEF.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63179-ammplify-malicious-pool.sol](patch/src/test/63179-ammplify-malicious-pool.sol);
[test/63179-ammplify-malicious-pool_patch.sol](test/63179-ammplify-malicious-pool_patch.sol) runs the
same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `newMaker(0xBEEF)` records 0xBEEF as the pool and `protocolTokens` drops from 1000 to 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `UnrecognizedPool`; `protocolTokens` stays 1000, no pool recorded |
| `test_patched_selfDeployedPoolRejected` (functionality) | PASS: a self-deployed pool contract and a pool from another factory are both refused; `protocolTokens` stays 1000 |
| `test_patched_factoryPoolAccepted` (functionality) | PASS: a pool a maker creates through the factory is accepted and recorded as the position's pool |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. The fix is line 7 of the source pane (marked as changed): the
`require(factory.isPool(candidate), "UnrecognizedPool")` that now opens `newMaker`. `Vulnerable` is
created by the exploit and has no source view of its own, so "Go to the fix" stops on the call into
it, `bug.newMaker(target)` on line 19, which now comes back reverted with `UnrecognizedPool`.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/63179.md
- Original report: https://github.com/sherlock-audit/2025-09-ammplify-judging
- Synthetic reduction: test/63179-ammplify-malicious-pool.sol (local reduction)

*Reference: [AuditVault finding 63179](https://github.com/Auditware/AuditVault/blob/main/findings/63179.md)*

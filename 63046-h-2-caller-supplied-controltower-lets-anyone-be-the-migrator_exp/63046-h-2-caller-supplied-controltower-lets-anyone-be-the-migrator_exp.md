# Caller-supplied ControlTower grants migrator power — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/input-validation/missing
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator.md -->
<!-- date: 2025-08 -->

**AuditVault finding:** `63046` · `H-2: Caller supplied `ControlTower` lets anyone be the migrator`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Caller-supplied ControlTower grants migrator power |
| **Protocol** | [[USG]] - Tangent |
| **Finding** | AuditVault #63046 |
| **Report** | [https://github.com/sherlock-audit/2025-08-usg-tangent-judging](https://github.com/sherlock-audit/2025-08-usg-tangent-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

This bug report is about a vulnerability found in a contract called the "2025-08-usg-tangent-judging" contract. The vulnerability was discovered by multiple individuals and can be exploited to drain a victim's collateral to an attacker's account. The root cause of this vulnerability is that the contract relies on a caller-provided parameter for role checks instead of using its own trusted state. This allows an attacker to pass a fake parameter and gain unauthorized access to the contract's functions. The impact of this vulnerability is significant as it can result in the loss of collateral and debt manipulation for multiple accounts. There are no specific conditions required for this attack to occur, making it a high-risk vulnerability. The report suggests implementing measures to prevent this type of exploit in the future.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator.sol.
// @> see the marked statement in the synthetic reduction
```

## Root cause

The caller-controlled input or stale state is trusted before the required uniqueness, bounds, authorization, accounting, or reentrancy invariant is enforced. The marked line in the synthetic contract intentionally preserves that ordering so the assertion is executable.

## Preconditions

- The vulnerable contract is deployed with the state described by the report.
- The attacker can reach the affected entry point (or submit the report's crafted input).

## Attack walkthrough

1. `Exploit.run()` initializes the minimal state from the report.
2. The marked vulnerable operation executes without its required check.
3. The contract records the resulting invariant violation and emits a `Proof` event.
4. The test asserts the harm; the passing trace is recorded at [output.txt:4](output.txt).

## Diagrams

```mermaid
flowchart TD
    A[Attacker supplies crafted input] --> B[Vulnerable operation]
    B --> C{Missing invariant check}
    C --> D[Security impact demonstrated]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable contract
    participant S as State
    A->>V: invoke affected entry point
    V->>S: apply unchecked update
    S-->>A: harm is observable
```

## Remediation

Apply the invariant before mutating state: accrue interest before adding principal; reject duplicate signers; use checked casts and bounded lengths; validate token/target/DAO identities; use `nonReentrant`; enforce slippage and fee equality; and validate the canonical authority or ownership relationship described by the report.

## Fix

**Check the market's own trusted ControlTower instead of a caller-supplied one.** `Market.migrateFrom`
no longer takes an `IControlTower` argument; it asks the market's own `controlTower` whether
`msg.sender` is a position migrator. This is the fix Tangent shipped for this issue
([commit 925e46f](https://github.com/Tangent-labs/tangent-contracts/commit/925e46fafbd3465feff24bfc4badfb64f3fc6a42)).
The storage layout is unchanged (the tower is a constant in this model, see Provenance); the only
interface change is the dropped parameter, as in the real fix.

```diff
-contract Market { bool public migrated; function migrateFrom(IControlTower tower) external { require(tower.isPositionMigrator(msg.sender),"not migrator"); migrated=true; } }
+contract Market { bool public migrated; IControlTower public constant controlTower = IControlTower(address(uint160(uint256(keccak256("Tangent.ControlTower"))))); function migrateFrom() external { require(controlTower.isPositionMigrator(msg.sender),"not migrator"); migrated=true; } } // FIX: check the market's own trusted controlTower; callers no longer supply it
```

The patched copy of the PoC's `Exploit` still sends the same `migrateFrom(address)` calldata with
its fake tower. It goes through a one-function interface, because the patched Market no longer
declares that function:

```diff
-        m.migrateFrom(fake); harmed=m.migrated(); emit Proof(harmed); require(harmed,"tower validated"); }
+        IMarketV1(address(m)).migrateFrom(fake); harmed=m.migrated(); emit Proof(harmed); require(harmed,"tower validated"); }
```

**Why it stops the exploit.** The attack works only because the Market asks whatever tower the
caller hands it, and the attacker's `FakeControlTower` approves everyone. With the fix the caller
has no say in which tower is consulted: the old selector matches no function and there is no
fallback, so `migrateFrom(fakeTower)` reverts with empty data and `run()` reverts with it.
`migrated` is never set. Calling the new `migrateFrom()` directly does not help either: the
trusted tower does not list the attacker, so it reverts with `not migrator`.

**Provenance.** The Sherlock issue (#61) has no mitigation section; the sponsor fixed it in commit
925e46f, which removes the `_controlTower` parameter from `migrateFrom`, `migrateTo`,
`reeantrancyOn` and `reeantrancyOff` and makes `_verifySenderMigrator()` read the stored
`controlTower`. The PoC's Market models only `migrateFrom`, so the patch applies the change there.
In Tangent the stored tower is written by the protocol when the market is initialized. In this
model the `Exploit` deploys the Market itself, so a tower passed in at deployment would be chosen
by the attacker; the patched Market therefore pins its canonical ControlTower as a constant
address, and the tests install a ControlTower with an admin-managed migrator list there.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator.sol](patch/src/test/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator.sol);
[test/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator_patch.sol](test/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the fake tower approves the `Exploit`, `migrateFrom` sets `migrated = true` and `Proof(true)` is emitted |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data on the `migrateFrom(fakeTower)` call; `harmed` stays false and no Market is left deployed |
| `test_patched_attackerCannotBeMigrator` | PASS: with the trusted tower installed, the old entry point fails and the attacker's `migrateFrom()` reverts with `not migrator`; `migrated` stays false |
| `test_patched_registeredMigratorCanMigrate` | PASS: the migrator registered in the trusted tower migrates (`migrated = true`); after deregistration it is rejected with `not migrator` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Market. "Go to the fix" stops on the `migrateFrom(fakeTower)` call,
which now reverts.

## How to reproduce

```bash
cd evm-hack-registry/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator.md)
- [https://github.com/sherlock-audit/2025-08-usg-tangent-judging](https://github.com/sherlock-audit/2025-08-usg-tangent-judging)
- [Synthetic test](test/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator.sol)

*Reference: https://github.com/sherlock-audit/2025-08-usg-tangent-judging*

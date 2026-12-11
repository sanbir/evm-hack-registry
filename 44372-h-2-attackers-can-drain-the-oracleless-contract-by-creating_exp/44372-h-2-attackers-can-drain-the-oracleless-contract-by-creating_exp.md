# OracleLess executes attacker-controlled target — AuditVault synthetic reduction

> **Vulnerability classes:** vuln/access-control/missing-auth · vuln/dependency/unsafe-external-call
>
> **Reproduction:** self-contained Foundry PoC with an offline synthetic contract. Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating.md -->
<!-- date: 2024-11 -->

**AuditVault finding:** `44372` · `H-2: Attackers can drain the `OracleLess` contract by creating an order with a `malicious tokenIn` and executing it with a `malicious target`.`

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — OracleLess executes attacker-controlled target |
| **Protocol** | [[Oku'S New Order Types Contract Contest]] |
| **Finding** | AuditVault #44372 |
| **Report** | [https://github.com/sherlock-audit/2024-11-oku-judging](https://github.com/sherlock-audit/2024-11-oku-judging) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating.md) |
| **Compiler** | `^0.8.24` (synthetic reduction) |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Vulnerable contract | Local synthetic vulnerable contract in `test/` |
| Bug class | See vulnerability-class tags above |

## TL;DR

The `OracleLess` contract has a vulnerability that allows attackers to drain all `USDT` from the contract. This is caused by the `createOrder()` function not verifying if the `tokenIn` is a legitimate ERC20 token and the `fillOrder()` function not checking if the `target` and `txData` are valid. This allows attackers to create an order with a malicious token and execute it with a malicious `target` and `txData`, resulting in all `USDT` being transferred to the attacker. A recommended solution is to implement a whitelist mechanism for `token`, `target`, and `txData` to prevent this vulnerability.

## Background

The upstream report is a Solidity finding. This page keeps the vulnerable statement and demonstrates its security consequence in a small, deterministic EVM model; no live RPC or external dependencies are required.

## The vulnerable code

```solidity
// The exact vulnerable pattern is retained in test/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating.sol.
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

**Only call whitelisted swap targets in fill.** `fill` now starts with `validateTarget(target)`,
which requires the target to be on a whitelist that the deployer curates through
`whitelistTargets`. This is the target whitelist Oku added to `OracleLess.fillOrder`
([gfx-labs/oku-custom-order-types@b449d79](https://github.com/gfx-labs/oku-custom-order-types/commit/b449d794cadc5125a6631447c48fb160d94bbeca)),
with the same toggle semantics and revert strings. `funds` keeps slot 0, the new mapping is
appended after it, and `fill` and `payout` keep their signatures.

```diff
-contract OracleLess { uint256 public funds=1000; function fill(address target) external { (bool ok,)=target.call(abi.encodeWithSelector(IOracleTarget.drain.selector)); require(ok,"target"); } function payout(address) external { funds=0; } }
+contract OracleLess { uint256 public funds=1000;
+    // FIX (Oku b449d79): only whitelisted swap targets may be called; the deployer (protocol) curates the list.
+    address public immutable targetSetter=msg.sender; mapping(address=>bool) public safeTargets;
+    function whitelistTargets(address[] calldata targets) external { require(msg.sender==targetSetter,"!Allowed to set targets"); for(uint256 i=0;i<targets.length;i++){ safeTargets[targets[i]]=!safeTargets[targets[i]]; } }
+    function validateTarget(address target) public view { require(safeTargets[target],"Target !Valid"); }
+    function fill(address target) external { validateTarget(target); (bool ok,)=target.call(abi.encodeWithSelector(IOracleTarget.drain.selector)); require(ok,"target"); } function payout(address) external { funds=0; } }
```

**Why it stops the exploit.** The attack needs `fill` to call a target the attacker picked: in
the vulnerable run, `MaliciousTarget.drain()` calls `payout` and `funds` drops from 1000 to 0.
With the fix, `fill` checks `safeTargets[target]` before the call. Nothing has whitelisted the
`MaliciousTarget`, so `fill` reverts with `Target !Valid`, `run()` reverts with it, and
OracleLess keeps all 1000 `funds`.

**Provenance.** The finding recommends a whitelist for `token`, `target` and `txData`. Oku's
audit-fix PR ([#1](https://github.com/gfx-labs/oku-custom-order-types/pull/1), linked from the
[Sherlock issue](https://github.com/sherlock-audit/2024-11-oku-judging/issues/357)) first answered
this issue with an order-creation fee (commit `a578f55`, "no whitelists"). A fee makes order spam
cost something but does not stop the drain. Oku then added the target whitelist in `b449d79`:
`AutomationMaster.safeTargets`, toggled by owner-approved target setters, and `fillOrder` calls
`MASTER.validateTarget(target)` first. A token whitelist on OracleLess followed (`2752c14`). This
synthetic model has no `AutomationMaster` and no tokens, so the patch puts the target whitelist on
OracleLess itself, with the deployer as the target setter. The model's `payout` stands in for "the
target's call moves OracleLess's tokens" and is left unguarded, as in the original reduction; the
fix is on the entry point the finding names.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating.sol](patch/src/test/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating.sol);
[test/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating_patch.sol](test/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `fill` calls the `MaliciousTarget`, `funds` goes from 1000 to 0, `Proof(0)` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Target !Valid`; step by step, `fill(MaliciousTarget)` reverts and `funds` stays 1000 |
| `test_patched_whitelistedTargetStillFills` | PASS: an outsider cannot whitelist; the deployer whitelists an honest router, two fills go through it with `funds` still 1000; toggling it off makes `fill` revert again |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `vault.fill(...)` call, which now
reverts with `Target !Valid`.

## How to reproduce

```bash
cd evm-hack-registry/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating_exp
forge test -vvvvv
```

The test is offline and uses only the shared `forge-std` library. The corresponding Playground bundle is generated from `scripts/poc-configs/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating.mjs`.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating.md)
- [https://github.com/sherlock-audit/2024-11-oku-judging](https://github.com/sherlock-audit/2024-11-oku-judging)
- [Synthetic test](test/44372-h-2-attackers-can-drain-the-oracleless-contract-by-creating.sol)

*Reference: https://github.com/sherlock-audit/2024-11-oku-judging*

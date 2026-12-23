# Level zero heartbeat blocks claims — AuditVault 63737

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63737.md -->
<!-- date: 2025-04 -->

> **Vulnerability classes:** vuln/oracle/stale-price · vuln/dos/frozen-funds

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 63737 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/63737-level-zero-heartbeat.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

A zero heartbeat is treated as an invalid oracle state and causes every reward claim to revert.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/63737-level-zero-heartbeat.sol](test/63737-level-zero-heartbeat.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Pass a non-zero oracle heartbeat instead of a hard-coded 0.** `heartbeat`, this model's
stand-in for the tolerance `StrategyLib.getAssets()` passes to `OracleLib.getPriceAndDecimals()`,
is now a configured 1 hour instead of 0. The freshness guard in `claim()`, the storage layout and
the interface are unchanged; only the declaration on line 7 changes. This follows the fix Level
shipped: in the fixes-review commit, `getAssets()` passes a per-strategy `config.heartbeat`
instead of the literal 0
([StrategyLib.sol at 5065d15](https://github.com/Level-Money/contracts/blob/5065d156f72b878db301907509eadb49760275d2/src/v2/common/libraries/StrategyLib.sol#L70-L71)).

```diff
 contract Vulnerable {
-    uint256 public heartbeat; bool public claimed; function claim() external { require(heartbeat != 0, "zero heartbeat"); claimed = true; }
+    uint256 public heartbeat = 1 hours; bool public claimed; function claim() external { require(heartbeat != 0, "zero heartbeat"); claimed = true; }
 }
```

**Why it stops the exploit.** In the real code `getPriceAndDecimals()` reverts with
`OracleLib: Stale price` when `block.timestamp > updatedAt + heartBeat`; with a heartbeat of 0
any price not written in the current block counts as stale, so `RewardsManager.reward()` reverts.
The model reduces this to `require(heartbeat != 0, "zero heartbeat")` in `claim()`. On the
original code the exploit's `claim()` call reverts and it records `success = true`. With the
patched heartbeat of 3600 seconds the same call succeeds, `claimed` becomes `true` and `success`
stays `false`.

**Provenance.** Pashov Audit Group's H-01
([report](https://github.com/pashov/audits/blob/master/team/md/Level-security-review_2025-04-09.md))
recommends calling `getPriceAndDecimals()` in `getAssets()` with a non-zero heartbeat of at least
3600 seconds. Comparing the review commit `08ffd7e` with the fixes-review commit `5065d15` shows
what Level shipped: a `uint256 heartbeat` field in `StrategyConfig`, passed as
`config.heartbeat`; the staleness check in `OracleLib` is unchanged. The reduced model has no
strategy config, oracle or setter (the `Exploit` deploys the contract itself), so the patch gives
the model's `heartbeat` the value the recommendation names, `1 hours`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63737-level-zero-heartbeat.sol](patch/src/test/63737-level-zero-heartbeat.sol);
[test/63737-level-zero-heartbeat_patch.sol](test/63737-level-zero-heartbeat_patch.sol) runs the
same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `claim()` reverts with `zero heartbeat`, `success == true` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `heartbeat == 3600`, `claim()` succeeds, `claimed == true`, `success == false` |
| `test_patched_userCanClaim` (functionality) | PASS: a user's direct `claim()` is recorded |
| `test_patched_guardUnchangedForZeroHeartbeat` | PASS: with `heartbeat` forced back to 0, `claim()` still reverts with `zero heartbeat` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `claim()` call in `attack()`,
which now returns successfully. The changed line is line 7 of the same file, the `heartbeat`
declaration in `Vulnerable`, marked a few lines above: the contract the exploit creates in its
constructor has no source view of its own, so the step stays on the call that runs it.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/63737.md
- Original report: https://github.com/pashov/audits/blob/master/team/md/Level-security-review_2025-04-09.md
- Synthetic reduction: test/63737-level-zero-heartbeat.sol (local reduction)

*Reference: [AuditVault finding 63737](https://github.com/Auditware/AuditVault/blob/main/findings/63737.md)*

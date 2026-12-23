# Zerem unlockExponent handling — AuditVault 20308

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/20308.md -->
<!-- date: 2022-11 -->

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/arithmetic/precision-loss

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 20308 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/20308-zerem-unlock-exponent.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

The unlock calculation only behaves as intended for exponent one; other exponents leave funds locked.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/20308-zerem-unlock-exponent.sol](test/20308-zerem-unlock-exponent.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Release the full balance on a linear schedule.** `unlock` subtracts `locked / 1` and no longer divides by `unlockExponent`. Storage layout and the function signature stay the same: `unlockExponent` is still stored and its getter still returns 2.

```diff
 contract Vulnerable {
-    uint256 public locked = 100; uint256 public unlockExponent = 2; function unlock() external { locked -= locked / unlockExponent; }
+    uint256 public locked = 100; uint256 public unlockExponent = 2; function unlock() external { locked -= locked / 1; }
 }
```

**Why it stops the exploit.** The attack calls `unlock()` once and records success when `locked()` is 50. With `unlockExponent` at 2 the original line subtracts `100 / 2`, so 50 stays locked. The patched line subtracts `100 / 1`, so `locked` goes from 100 to 0, `locked() == 50` is false, `success` stays false, and the exploit's ETH balance is unchanged. A second `unlock()` on a zero balance stays at 0.

**Provenance.** Pashov's H-01 recommends redesigning `unlockExponent` or hardcoding a linear schedule, exponent 1 ([Pashov Audit Group, 2022-11-01 Zerem](https://github.com/solodit/solodit_content/blob/main/reports/Pashov%20Audit%20Group/2022-11-01-Zerem.md)). The client response says the exponent logic was removed. The public repository [hananbeer/zerem](https://github.com/hananbeer/zerem) still computes `deltaTimeNormalized ** unlockExponent` as of `fc2a184` (2023-04-11); commit `5fbd3ee` (2022-11-22) only deletes the unused `_getWithdrawableAmount_old`. No removal commit was found, so this patch follows the recommendation inside the reduced model: the one-step unlock divides by the constant 1, which is what exponent 1 already did here (`100 - 100/1 = 0`). The report also describes exponent 0 leaving only `totalAmount / 1e8` withdrawable, and exponent greater than 1 unlocking the full amount too early. This PoC does not run that curve; it only shows exponent 2 leaving 50 of 100 locked. The finding's report link (`reports/Pashov/2022-11-01-Zerem.md`) does not resolve; the file is under `reports/Pashov Audit Group/`.

**Verified with Foundry.** Patched source: [patch/src/test/20308-zerem-unlock-exponent.sol](patch/src/test/20308-zerem-unlock-exponent.sol); tests: [test/20308-zerem-unlock-exponent_patch.sol](test/20308-zerem-unlock-exponent_patch.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `success` is true; `unlock` leaves `locked` at 50 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `locked` is 0, `success` is 0, `unlockExponent` stays 2 |
| `test_patched_linearUnlockReleasesAll` (functionality) | PASS: one `unlock` takes `locked` from 100 to 0; a second call stays at 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the return from `bug.unlock()` in `attack()`, after which `locked` is 0 instead of 50; the changed line itself, `Vulnerable.unlock` on line 7, is marked in the Source pane, because the `Vulnerable` instance the exploit creates has no step view of its own.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/20308.md
- Original report: https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2022-11-01-Zerem.md
- Synthetic reduction: test/20308-zerem-unlock-exponent.sol (local reduction)

*Reference: [AuditVault finding 20308](https://github.com/Auditware/AuditVault/blob/main/findings/20308.md)*

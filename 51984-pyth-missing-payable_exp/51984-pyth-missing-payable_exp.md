# Pyth validation is not payable — AuditVault 51984

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51984.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/input-validation/missing · vuln/logic/missing-validation

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 51984 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/51984-pyth-missing-payable.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

The update function is non-payable, so a caller cannot forward the provider fee.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/51984-pyth-missing-payable.sol](test/51984-pyth-missing-payable.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Mark `validatePrices` payable so a caller can forward the provider fee.** `validatePrices` is marked `payable`. Storage layout and the rest of the interface are unchanged. The reduced body stays empty. This is the fix Relative Finance shipped: Halborn recommended adding `payable`, and the finding records **SOLVED** with that keyword on `validatePrices` ([Halborn RFX v2.1](https://www.halborn.com/audits/rfx-exchange/v21)).

```diff
 contract Vulnerable {
-    function validatePrices() external { }
+    function validatePrices() external payable { }
 }
```

**Why it stops the exploit.** `attack{value: 1 wei}()` forwards that wei to `validatePrices`. On the original code the non-payable dispatcher rejects the call, `Exploit.success` is true, the victim balance stays 0, and the exploit keeps the 1 wei (Playground profit 1). With the fix the same call succeeds, `success` is false, the victim holds 1 wei, the exploit balance is 0, and Playground profit is 0. A zero-value call still succeeds.

**Provenance.** Halborn recommended adding `payable` to `validatePrices` and `setPricesForAtomicAction`. The [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/51984-missing-payable-keyword-renders-some-functions-useless-halbo.md) records that Relative Finance added `payable`, remediation hash `53b871efdaa63437c8397aa7bae4f3cdb6364ae5`. The cited `relative-finance/rfx-contracts` GitHub repo currently returns 404, so that commit could not be re-read; the finding quotes the patched signatures. This PoC models only `validatePrices`, so the patch adds `payable` to that function. The existing Remediation section is generic and does not name the payable change.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/51984-pyth-missing-payable.sol](patch/src/test/51984-pyth-missing-payable.sol); [test/51984-pyth-missing-payable_patch.sol](test/51984-pyth-missing-payable_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 1 wei call fails, `Exploit.success` is true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `success` is false, victim holds 1 wei, exploit balance 0 |
| `test_patched_validatePricesAcceptsFee` (functionality) | PASS: zero-value call leaves balance 0; 1 wei then 2 wei leave the victim with 3 wei |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the payable `validatePrices`. "Go to the fix" stops on the forwarded call, which now returns success.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/51984.md
- Original report: https://www.halborn.com/audits/rfx-exchange/v21
- Synthetic reduction: test/51984-pyth-missing-payable.sol (local reduction)

*Reference: [AuditVault finding 51984](https://github.com/Auditware/AuditVault/blob/main/findings/51984.md)*

# Mass — low-level call to an empty account falsely succeeds

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/29664-lack-of-contract-existence-checks-on-low-level-calls-trailof.md -->
<!-- date: 2023-02 -->

> **Vulnerability classes:** vuln/dependency/unsafe-external-call · vuln/input-validation/missing · vuln/logic/wrong-condition

> **Reproduction:** Fully local synthetic; run [forge test](.) and inspect [output.txt](output.txt). The Playground bundle replays the same 29664-low-level-call-missing-existence-check invariant.

## Key info

| Field | Value |
| --- | --- |
| Loss | A wallet can record successful execution while no implementation code ran |
| Vulnerable contract | CallHelper / Proxy (reconstructed) |
| Attacker EOA | 0x1111111111111111111111111111111111111111 (synthetic caller) |
| Attack contract | [Exploit](test/29664-low-level-call-missing-existence-check.sol) |
| Attack tx | Local `Exploit.run()` call (no historical transaction) |
| Chain · block · date | Ethereum · local stub 0x1181d03 · 2023-02 |
| Compiler | Solidity 0.8.35 (pragma ^0.8.24) |
| Bug class | vuln/dependency/unsafe-external-call · vuln/input-validation/missing · vuln/logic/wrong-condition |

## TL;DR

The helper accepts delegatecall success from an account with no code. EVM semantics return true for an empty destination, so the caller observes success without executing the requested payload.

## Background

AuditVault finding [29664-low-level-call-missing-existence-check](https://github.com/Auditware/AuditVault/blob/main/findings/29664-lack-of-contract-existence-checks-on-low-level-calls-trailof.md) is an audit-time issue rather than a historical exploit. This write-up reduces the report to one state transition and keeps the claimed harm assertion executable offline.

## The vulnerable code

The minimized source is explicitly marked **RECONSTRUCTED** and preserves the report's blamed operation with an `@> VULN` marker in [test/29664-low-level-call-missing-existence-check.sol](test/29664-low-level-call-missing-existence-check.sol). It is byte-identical to the Playground synthetic source. No verified production source was available in this local checkout.

## Root cause

functionDelegateCallUnverified omits an extcodesize/code.length check before accepting success.

## Preconditions

The affected protocol path is deployed; the attacker can reach the public operation described in the report. The synthetic removes unrelated integrations while preserving the state and authorization assumptions required for the finding.

## Attack walkthrough

1. delegatecall to 0xBEEF returns true, while code.length remains zero and no state change occurs.
2. The `run()` method requires the broken invariant and sets `confirmed`; the Forge trace records a passing test at [output.txt:355](output.txt).
3. The remediation is to validate the accounting/state transition before accepting the external call or to consume the one-time state.

## Diagrams

```mermaid
flowchart TD
    A["Attacker invokes public path"] --> B["Vulnerable state transition"]
    B --> C["Inconsistent accounting or revert"]
    C --> D["Reported protocol harm"]
```

## Remediation

Validate external addresses and returned balances before updating state, and make each one-time transition explicit. Add invariant tests covering zero/deflationary/epoch-boundary inputs.

## Fix

**Treat a delegatecall to a codeless target as a failure.** `functionDelegateCallUnverified`
now checks the result the way Nested's verified `functionDelegateCall` does: when the
delegatecall succeeds but returns no data, the target must have code, otherwise the call reverts
with `Address: call to non-contract`. Nothing else changes: the storage layout, the function's
signature and `run()` are as before.

```diff
         (bool success, bytes memory returndata) = target.delegatecall(data);
-        // @> VULN: no target.code.length check is made before accepting success.
+        // FIX: verify the result as functionDelegateCall does: a codeless target is not success.
         if (success) {
+            if (returndata.length == 0) require(target.code.length > 0, "Address: call to non-contract");
             return returndata;
         }
         revert("delegatecall failed");
```

**Why it stops the exploit.** `run()` delegatecalls the empty account `0xBEEF`; the EVM returns
`success = true` with no return data although no code ran. The new check sees empty return data
and `0xBEEF.code.length == 0` and reverts with `Address: call to non-contract`. The run is rolled
back: `callbackReportedSuccess` and `confirmed` stay `false`, so no success is recorded for a
payload that never executed. Delegatecalls to real implementations still work, including ones that
return nothing, because those targets have code.

**Provenance.** Trail of Bits' fix review ([report](https://github.com/trailofbits/publications/blob/master/reviews/2023-02-nestedfinance-smartcontracts-securityreview.pdf),
appendix E) marks TOB-NESTED-2 as partially resolved in PR #102 of Nested's private
`nested-core-tetris` repository: Nested removed `functionDelegateCallUnverified` and calls the
HyVM through the verified `functionDelegateCall`; `Proxy.huff` kept its unchecked calls. In this
reduction `run()` calls the helper by name, so the patch gives the helper `functionDelegateCall`'s
result check instead of deleting it (OpenZeppelin's `verifyCallResultFromTarget` rule: empty
return data from a successful call requires code at the target). The revert message is
OpenZeppelin's; the text of Nested's private `CallHelper` is not public.

**Verified with Foundry.** The patched copy of the PoC's contract is
[patch/src/test/29664-low-level-call-missing-existence-check.sol](patch/src/test/29664-low-level-call-missing-existence-check.sol);
[test/29664-low-level-call-missing-existence-check_patch.sol](test/29664-low-level-call-missing-existence-check_patch.sol)
runs the same `Exploit.run()` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reproduces_audit_harm` (control, original code) | PASS: the delegatecall to the codeless `0xBEEF` is accepted and `confirmed` is set |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `Address: call to non-contract`; `callbackReportedSuccess` and `confirmed` stay `false` |
| `test_patched_delegatecallToRealCodeStillWorks` (functionality) | PASS: a real implementation writes the caller's storage and returns 42; one that returns nothing is accepted; a reverting one still fails with `delegatecall failed` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed helper. "Go to the fix" stops on the new code-existence check that
reverts.

## How to reproduce

```bash
cd 29664-low-level-call-missing-existence-check_exp
forge test -vvv
```

The browser replay uses `scripts/poc-configs/29664-low-level-call-missing-existence-check.mjs` and the same local-deploy `Exploit` contract.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/29664-lack-of-contract-existence-checks-on-low-level-calls-trailof.md)
- [Trail of Bits report](https://github.com/trailofbits/publications/blob/master/reviews/2023-02-nestedfinance-smartcontracts-securityreview.pdf)
- Reduced local source: [test/29664-low-level-call-missing-existence-check.sol](test/29664-low-level-call-missing-existence-check.sol)
- Forge regression: [test/29664-low-level-call-missing-existence-check_exp.sol](test/29664-low-level-call-missing-existence-check_exp.sol)


# LMCV — failed Hyperlane message replay mints dPRIME repeatedly

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo.md -->
<!-- date: 2024-01 -->

> **Vulnerability classes:** vuln/bridge/replay · vuln/bridge/missing-validation · vuln/logic/state-update

> **Reproduction:** Fully local, cheatcode-free synthetic. Run `forge test -vvv` in this folder.

## Key info

| Field | Value |
| --- | --- |
| Protocol | LMCV |
| Finding | AuditVault 50682 |
| Impact | High |
| Reproduction | Local synthetic; no mainnet fork |
| Vulnerable contract | See `test/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo.sol` |
| Compiler | Solidity 0.8.24 |

## TL;DR

A failed Hyperlane transfer remains in failedMessages after retry succeeds. The exact same origin, recipient, and nonce can be retried repeatedly, minting the amount again each time.

## Vulnerable code

The minimized contract preserves the report’s blamed operation with an `@> VULN` marker in [the synthetic](test/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo.sol).

## Root cause

retry reads the retained amount then mints it in a try block. Its successful branch emits ReceivedTransferRemote but never clears failedMessages. The retry is therefore not a one-time state transition.

## Preconditions

The relevant protocol integration is configured and holds the affected asset or retained message. No privileged bypass beyond the intended caller is required for the demonstrated broken path.

## Attack walkthrough

The local reproduction stores one 100-unit failed message, calls retry twice, and proves the recipient holds 200 dPRIME while the failed message still records 100.

## Diagrams

```mermaid
flowchart TD
    A["LMCV Hyperlane Connector
failedMessages retained
retry #1 mints 100
retry #2 mints another 100
recipient holds 200"] --> B["undefined"]
    B --> C["undefined"]
    C --> D["undefined"]
    D --> E["undefined"]
```

## Impact

The synthetic ends with an on-chain `require` proving the report’s concrete harm, rather than merely proving a function can be called.

## Remediation

Delete failedMessages[_origin][_recipient][_nonce] before the mint (or otherwise atomically mark it consumed). If mint can fail, preserve the entry only on failure.

## Fix

**Delete the failed message when its retry succeeds.** `retry` now runs
`delete failedMessages[_origin][_recipient][_nonce]` in its success branch, before emitting
`ReceivedTransferRemote`. This is the fix DAM Finance shipped in commit cfc13a8, as recorded in
Halborn's [LMCV part 3 assessment](https://www.halborn.com/audits/damfinance/lmcv-part-3-smart-contract-security-assessment)
(HAL-01, SOLVED). Nothing else changes: same storage layout, interface and events.

```diff
         // The audited implementation's retry body is preserved verbatim.
         try DPrimeLike(address(dPrimeContract)).mint(_recipient, amount) {
-            // @> VULN: no `delete failedMessages[_origin][_recipient][_nonce]` after successful mint.
-            // FIX: delete the failed-message entry before (or atomically with) the successful retry.
+            // FIX (DAM Finance commit cfc13a8): a successful retry consumes its failed message.
+            delete failedMessages[_origin][_recipient][_nonce];
             emit ReceivedTransferRemote(_origin, _recipient, amount);
         } catch {
             emit FailedTransferRemote(_origin, _recipient, _nonce, amount);
```

**Why it stops the exploit.** The attack retries one 100 dPRIME failed message twice. With the
fix the first retry mints 100 and deletes the entry, so the second retry reads an amount of 0 and
mints nothing. The exploit's `require(afterSecondRetry == AMOUNT * 2)` then reverts with
`failed message was not replayed`, and the whole run rolls back: the recipient ends with 0 dPRIME
instead of 200. Retried step by step without that final check, one 100-unit message pays out
exactly 100, however many times it is retried. A retry whose mint fails takes the `catch` branch
and keeps the message for a later retry.

**Provenance.** Halborn recommended that `retry` delete successfully retried messages from
`failedMessages`, and its remediation plan says DAM Finance did so in commit
[cfc13a8](https://github.com/DecentralizedAssetManagement/lmcv/commit/cfc13a806ba391c8875f9d363ee5b35b9a8f8acf).
That repository is not publicly reachable, so the commit's code could not be read; the placement
of the delete is ours. It sits in the success branch of the `try`, which makes it atomic with the
mint, matching both the report's description and this write-up's Remediation ("preserve the entry
only on failure").

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo.sol](patch/src/test/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo.sol);
[test/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo_patch.sol](test/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_replays_one_failed_message_for_two_mints` (control, original code) | PASS: one 100-unit failed message mints 200 dPRIME and stays recorded at 100 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `failed message was not replayed`, 0 dPRIME minted; step by step, 3 retries of one 100-unit message pay out 100 |
| `test_patched_retryDeliversOnceAndConsumesOnlyThatMessage` (functionality) | PASS: each retry delivers its amount once (alice 100 + 40, bob 7) and deletes only its own entry |
| `test_patched_failedRetryKeepsMessage` (functionality) | PASS: a retry whose mint reverts emits `FailedTransferRemote` and keeps the 100-unit message |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed connector. "Go to the fix" stops on the `delete` that consumes the
message after the first successful retry.

## How to reproduce

```bash
cd /workspaces/RustroverProjects/audits/evm-hack-registry/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo_exp
forge test -vvv
```

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo.md)
- [Halborn assessment](https://www.halborn.com/audits/)
- Reduced local source: [test/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo.sol](test/50682-unlimited-minting-by-reusing-failed-hyperlane-messages-halbo.sol)

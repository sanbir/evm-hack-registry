# CAP Labs — unvalidated vault address inflates interest rates

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r.md -->
<!-- date: 2025-05 -->

> **Vulnerability classes:** vuln/oracle/price-manipulation · vuln/input-validation/missing · vuln/dependency/unsafe-external-call

> **Reproduction:** Fully local synthetic; run [forge test](.) and inspect [output.txt](output.txt). The Playground bundle replays the same 61535-unvalidated-vault-address-interest-rate invariant.

## Key info

| Field | Value |
| --- | --- |
| Loss | Borrowers can be charged an attacker-selected, inflated utilization rate |
| Vulnerable contract | VaultAdapter (reconstructed) |
| Attacker EOA | 0x1111111111111111111111111111111111111111 (synthetic caller) |
| Attack contract | [Exploit](test/61535-unvalidated-vault-address-interest-rate.sol) |
| Attack tx | Local `Exploit.run()` call (no historical transaction) |
| Chain · block · date | Ethereum · local stub 0x1181d03 · 2025-05 |
| Compiler | Solidity 0.8.35 (pragma ^0.8.24) |
| Bug class | vuln/oracle/price-manipulation · vuln/input-validation/missing · vuln/dependency/unsafe-external-call |

## TL;DR

VaultAdapter.rate accepts any vault address and trusts its currentUtilizationIndex/utilization responses. A malicious implementation returns extreme values and permanently updates the rate state.

## Background

AuditVault finding [61535-unvalidated-vault-address-interest-rate](https://github.com/Auditware/AuditVault/blob/main/findings/61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r.md) is an audit-time issue rather than a historical exploit. This write-up reduces the report to one state transition and keeps the claimed harm assertion executable offline.

## The vulnerable code

The minimized source is explicitly marked **RECONSTRUCTED** and preserves the report's blamed operation with an `@> VULN` marker in [test/61535-unvalidated-vault-address-interest-rate.sol](test/61535-unvalidated-vault-address-interest-rate.sol). It is byte-identical to the Playground synthetic source. No verified production source was available in this local checkout.

## Root cause

rate performs an external IVault call before validating that _vault is an approved vault.

## Preconditions

The affected protocol path is deployed; the attacker can reach the public operation described in the report. The synthetic removes unrelated integrations while preserving the state and authorization assumptions required for the finding.

## Attack walkthrough

1. A malicious vault returns 1,000,000 ether; rate records that index and returns an inflated answer.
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

**Store utilization index and lastUpdate per vault.** `rate` now reads and writes `vaultIndex[_vault]` and `vaultLastUpdate[_vault]`. The original `lastIndex`, `lastUpdate` and `utilizationMultiplier` slots stay in place, and the two mappings are appended after them. The `rate(address,address)` signature is unchanged. This is the fix CAP Labs shipped ([PR #100](https://github.com/cap-labs-dev/cap-contracts/pull/100)): `utilizationData` is keyed by vault and asset instead of by asset alone.

```diff
     uint256 public utilizationMultiplier = 1e18;
+    mapping(address => uint256) public vaultIndex;
+    mapping(address => uint256) public vaultLastUpdate;
 
     function rate(address _vault, address _asset) external returns (uint256 latestAnswer) {
         uint256 elapsed;
         uint256 utilization;
-        if (block.timestamp > lastUpdate) {
+        if (block.timestamp > vaultLastUpdate[_vault]) {
             uint256 index = IVaultRate(_vault).currentUtilizationIndex(_asset);
-            elapsed = block.timestamp - lastUpdate;
+            elapsed = block.timestamp - vaultLastUpdate[_vault];
             if (elapsed != block.timestamp) {
-                utilization = (index - lastIndex) / elapsed;
+                utilization = (index - vaultIndex[_vault]) / elapsed;
             } else {
                 utilization = IVaultRate(_vault).utilization(_asset);
             }
-            lastIndex = index;
-            lastUpdate = block.timestamp;
+            vaultIndex[_vault] = index;
+            vaultLastUpdate[_vault] = block.timestamp;
         } else {
             utilization = IVaultRate(_vault).utilization(_asset);
         }
-        // @> VULN: the caller-supplied _vault is never validated against an allowlist.
+        // FIX: index and lastUpdate are stored per vault, so a caller-supplied
+        // vault cannot overwrite the shared lastIndex / lastUpdate slots.
         latestAnswer = utilization * utilizationMultiplier / 1e18;
     }
```

**Why it stops the exploit.** `run()` still calls `rate` with the malicious vault, and that vault still returns `1_000_000 ether`. The patched adapter writes that index into `vaultIndex[malicious]`. The shared `lastIndex` stays `0`, so `require(adapter.lastIndex() == 1_000_000 ether)` reverts with `crafted index not recorded`. `confirmed` stays false. An honest vault can still call `rate` and store its own index.

**Provenance.** Trail of Bits recommended access control on `rate` or a vault allowlist. CAP Labs instead isolated utilization state per vault-asset pair in [PR #100](https://github.com/cap-labs-dev/cap-contracts/pull/100) (commit `6f5d058`); the report's fix log records TOB-CAP-12 as resolved that way. This patch applies that isolation to the reduced adapter.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61535-unvalidated-vault-address-interest-rate.sol](patch/src/test/61535-unvalidated-vault-address-interest-rate.sol); [test/61535-unvalidated-vault-address-interest-rate_patch.sol](test/61535-unvalidated-vault-address-interest-rate_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reproduces_audit_harm` (control, original code) | PASS: malicious vault records `lastIndex = 1_000_000 ether` and `confirmed` is set |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `crafted index not recorded`; `lastIndex` stays 0 and `confirmed` stays false |
| `test_patched_honestVaultRateStillWorks` (honest vault still works) | PASS: honest `rate` returns `1 ether` and stores index `2 ether`; a later malicious call leaves that slot unchanged |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed adapter. "Go to the fix" stops on the `lastIndex` check that now reverts.

## How to reproduce

```bash
cd 61535-unvalidated-vault-address-interest-rate_exp
forge test -vvv
```

The browser replay uses `scripts/poc-configs/61535-unvalidated-vault-address-interest-rate.mjs` and the same local-deploy `Exploit` contract.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r.md)
- [Trail of Bits report](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf)
- Reduced local source: [test/61535-unvalidated-vault-address-interest-rate.sol](test/61535-unvalidated-vault-address-interest-rate.sol)
- Forge regression: [test/61535-unvalidated-vault-address-interest-rate_exp.sol](test/61535-unvalidated-vault-address-interest-rate_exp.sol)


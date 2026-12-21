# CAP Labs — health and slashable collateral disagree

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61537-discrepancy-between-health-calculation-and-slashable-collate.md -->
<!-- date: 2025-05 -->

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/logic/state-update · vuln/dos/frozen-funds

> **Reproduction:** Fully local synthetic; run [forge test](.) and inspect [output.txt](output.txt). The Playground bundle replays the same 61537-health-vs-slashable-collateral invariant.

## Key info

| Field | Value |
| --- | --- |
| Loss | Liquidation leaves fresh collateral protected; the protocol absorbs the uncovered amount |
| Vulnerable contract | Delegation/NetworkMiddleware (reconstructed) |
| Attacker EOA | 0x1111111111111111111111111111111111111111 (synthetic caller) |
| Attack contract | [Exploit](test/61537-health-vs-slashable-collateral.sol) |
| Attack tx | Local `Exploit.run()` call (no historical transaction) |
| Chain · block · date | Ethereum · local stub 0x1181d03 · 2025-05 |
| Compiler | Solidity 0.8.35 (pragma ^0.8.24) |
| Bug class | vuln/logic/incorrect-state-transition · vuln/logic/state-update · vuln/dos/frozen-funds |

## TL;DR

coverage includes current collateral while slashTimestamp limits slashing to the previous epoch. A fresh rescue deposit improves health but cannot be slashed in liquidation.

## Background

AuditVault finding [61537-health-vs-slashable-collateral](https://github.com/Auditware/AuditVault/blob/main/findings/61537-discrepancy-between-health-calculation-and-slashable-collate.md) is an audit-time issue rather than a historical exploit. This write-up reduces the report to one state transition and keeps the claimed harm assertion executable offline.

## The vulnerable code

The minimized source is explicitly marked **RECONSTRUCTED** and preserves the report's blamed operation with an `@> VULN` marker in [test/61537-health-vs-slashable-collateral.sol](test/61537-health-vs-slashable-collateral.sol). It is byte-identical to the Playground synthetic source. No verified production source was available in this local checkout.

## Root cause

The two calculations use different time bases: current coverage versus historical slashable deposits.

## Preconditions

The affected protocol path is deployed; the attacker can reach the public operation described in the report. The synthetic removes unrelated integrations while preserving the state and authorization assumptions required for the finding.

## Attack walkthrough

1. 100 mature + 50 fresh collateral gives coverage 150 but only 100 slashable; liquidation leaves the mismatch.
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

**Cap coverage at the slashable collateral.** `coverage()` now returns the minimum of `currentCollateral` and `slashableCollateral`. A fresh deposit still raises current collateral, but it no longer raises coverage above what liquidation can slash. Storage layout and the external interface are unchanged. This is the reduced form of the fix CAP Labs shipped ([PR #115](https://github.com/cap-labs-dev/cap-contracts/pull/115)): `coverage()` returns `Math.min(slashableCollateral, currentDelegation)`.

```diff
     function coverage() external view returns (uint256) {
-        return currentCollateral;
+        return currentCollateral < slashableCollateral ? currentCollateral : slashableCollateral;
     }
```

**Why it stops the exploit.** `run()` deposits 100 mature and 50 fresh, then requires `coverage() == 150`. After the cap, current is 150 and slashable is 100, so coverage is 100. The require reverts with `fresh collateral did not improve health`. `liquidate()` never runs, `slashed` stays 0, and `confirmed` stays false.

**Provenance.** Trail of Bits TOB-CAP-14 recommended making every health-contributing deposit slashable ([report](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf)). CAP Labs instead capped coverage at slashable collateral in [PR #115](https://github.com/cap-labs-dev/cap-contracts/pull/115) (commit `a598d78`); the report's fix log records the finding as resolved that way. The patch applies only that coverage cap. PR #115's `slashTimestamp` decrement when the timestamp equals `block.timestamp` is a separate same-block guard and is left out. The write-up Remediation section talks about validating addresses and one-time transitions; that text does not match this finding or the shipped fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61537-health-vs-slashable-collateral.sol](patch/src/test/61537-health-vs-slashable-collateral.sol); [test/61537-health-vs-slashable-collateral_patch.sol](test/61537-health-vs-slashable-collateral_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_reproduces_audit_harm` (control, original code) | PASS: 100 mature + 50 fresh gives coverage 150 and slashable 100; liquidation slashes 100 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `fresh collateral did not improve health`; `confirmed` stays false, `slashed` stays 0 |
| `test_patched_matureCoverageAndLiquidationStillWork` (functionality) | PASS: mature 100 still reports coverage 100; a later fresh 50 leaves coverage at 100; liquidation slashes 100 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same run against the fixed accounting. "Go to the fix" stops on the `coverage() == 150` check that now reverts.

## How to reproduce

```bash
cd 61537-health-vs-slashable-collateral_exp
forge test -vvv
```

The browser replay uses `scripts/poc-configs/61537-health-vs-slashable-collateral.mjs` and the same local-deploy `Exploit` contract.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/61537-discrepancy-between-health-calculation-and-slashable-collate.md)
- [Trail of Bits report](https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf)
- Reduced local source: [test/61537-health-vs-slashable-collateral.sol](test/61537-health-vs-slashable-collateral.sol)
- Forge regression: [test/61537-health-vs-slashable-collateral_exp.sol](test/61537-health-vs-slashable-collateral_exp.sol)


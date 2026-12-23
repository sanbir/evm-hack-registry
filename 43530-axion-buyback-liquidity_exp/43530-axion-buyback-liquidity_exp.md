# AXION buyback liquidity burn — AuditVault 43530

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/43530.md -->
<!-- date: 2024-10 -->

> **Vulnerability classes:** vuln/oracle/spot-price · vuln/logic/price-calculation

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 43530 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/43530-axion-buyback-liquidity.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

The V3AMO buyback uses a spot-derived amount and burns ten times the requested liquidity.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/43530-axion-buyback-liquidity.sol](test/43530-axion-buyback-liquidity.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Burn only the requested liquidity, not ten times that amount.** `burn` now
subtracts `requested` from `liquidity` instead of `requested * 10`. Storage
layout and the external interface are unchanged. This is the intent of the fix
AXION shipped ([liquidity-amo PR 7](https://github.com/AXION-MONEY/liquidity-amo/pull/7)):
size the buyback from `quoteSwap` to the target price, then remove only that
liquidity.

```diff
-    uint256 public liquidity = 1000; uint256 public spotPrice = 1; function burn(uint256 requested) external { liquidity -= requested * 10; }
+    uint256 public liquidity = 1000; uint256 public spotPrice = 1; function burn(uint256 requested) external { liquidity -= requested; }
```

**Why it stops the exploit.** `attack()` still calls `burn(10)`. The patched
victim removes 10, so `liquidity` ends at 990 rather than 900. The success
check looks for 900 and stays false. An honest `burn(25)` still leaves 975.

**Provenance.** Sherlock H-1
([issue 114](https://github.com/sherlock-audit/2024-10-axion-judging/issues/114),
AuditVault 43530) recommended `quoteSwap` until the target price. AXION
confirmed the issue and shipped that sizing in
[PR 7](https://github.com/AXION-MONEY/liquidity-amo/pull/7): `_unfarmBuyBurn()`
quotes the USD needed to reach `targetSqrtPriceX96`, converts that amount to
liquidity with V3 math, and caps the burn at the position. This reduction has
no pool or quoter; it models the over-burn as `requested * 10`. The patch
applies the same intent: burn the requested amount. The Remediation section
above is generic and does not match the finding or the shipped fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/43530-axion-buyback-liquidity.sol](patch/src/test/43530-axion-buyback-liquidity.sol);
[test/43530-axion-buyback-liquidity_patch.sol](test/43530-axion-buyback-liquidity_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `burn(10)` leaves `liquidity` at 900 and `success` is true |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `burn(10)` leaves `liquidity` at 990 and `success` is false |
| `test_patched_burnRemovesRequestedAmount` (honest burns) | PASS: `burn(25)` then `burn(75)` leave 975 then 900 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on `attack()`'s `burn(10)` call (line 19): `Vulnerable` is created by
the exploit and has no source view of its own. The changed line is line 7 of the same file,
marked in the Source pane, where `burn` now subtracts the requested 10.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/43530.md
- Original report: https://github.com/sherlock-audit/2024-10-axion-judging
- Synthetic reduction: test/43530-axion-buyback-liquidity.sol (local reduction)

*Reference: [AuditVault finding 43530](https://github.com/Auditware/AuditVault/blob/main/findings/43530.md)*

# Shiny Pawn — off-chain offer amount creates underwater loans

> **Vulnerability classes:** vuln/oracle/missing-validation · vuln/logic/liquidation-logic
>
> **Reproduction:** local synthetic Foundry reduction; the complete passing trace is in [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64681-h-01-protocol-insolvency-risk-due-to-lack-of-on-chain-oracle.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| Loss | A collateral fall leaves 200 units of modeled bad debt; no live funds are moved. |
| Vulnerable contract | `Pawn.pawn` / `Pawn.liquidate` in [test/64681-h-01-protocol-insolvency-risk-lack-on-chain-oracle.sol](test/64681-h-01-protocol-insolvency-risk-lack-on-chain-oracle.sol) |
| Attacker EOA | `0x1111111111111111111111111111111111111111` |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.run()` |
| Chain · block · date | Ethereum model · block 0 · synthetic |
| Compiler | Solidity `^0.8.24` |
| Bug class | Missing on-chain LTV oracle and health-based liquidation |

## TL;DR

Pawn trusts a backend-signed `offerAmount` without checking collateral value on-chain, then permits liquidation only after a deadline. A price drop during the term creates bad debt that cannot be liquidated early.

## Background

RWA-backed lending needs an on-chain valuation or conservative LTV bound. A time-only liquidation condition cannot respond to an underwater position while the loan is still active.

## The vulnerable code

```solidity
function pawn(uint256 collateralValue, uint256 offerAmount, uint256 deadline) external returns (uint256 id) {
    // @> VULN: signed offer is accepted without on-chain LTV/oracle validation.
    id = nextId++;
    positions[id] = Position(offerAmount, collateralValue, deadline, true);
}
```

## Root cause

The protocol imports risk decisions from an off-chain signer and exposes no health-factor liquidation path. When collateral falls, borrower incentives and protocol recovery diverge.

## Preconditions

- A backend signs an offer near the maximum intended LTV.
- Collateral value drops before the loan deadline.
- `liquidate` checks only `now >= deadline`.

## Attack walkthrough

1. Originate 1,800 against a 2,000 appraisal with deadline 1,000.
2. Update modeled collateral to 1,600.
3. Liquidation at timestamp 500 reverts; `badDebt` is 200. See [output.txt:4](output.txt#L4).

## Diagrams

```mermaid
sequenceDiagram
    participant B as Borrower
    participant P as Pawn
    participant M as Market
    B->>P: pawn(collateral=2000, offer=1800)
    M-->>P: collateral falls to 1600
    B->>P: liquidate at t=500
    P-->>B: revert (deadline is 1000)
    Note over P: 200 bad debt remains
```

## Remediation

Validate `offerAmount <= collateralValue * maxLtv` against a trusted, fresh oracle at origination. Add health-factor liquidation during the term, normalize decimals, and define stale-feed behavior.

## Fix

**Cap the loan-to-value at origination and allow liquidation of unhealthy loans during the term.**
`pawn()` now rejects an offer above 80% of the collateral value, and `liquidate()` also opens
before the deadline once the debt exceeds 85% of the collateral value. Nothing else changes: the
storage layout, the function signatures and the `Exploit` are as before.

```diff
     function pawn(uint256 collateralValue, uint256 offerAmount, uint256 deadline) external returns (uint256 id) {
-        // @> VULN: backend-signed offerAmount is accepted without on-chain LTV/oracle validation.
+        require(offerAmount * 10_000 <= collateralValue * 8_000, "LTV too high"); // FIX: max 80% LTV at origination
         id = nextId++;
         positions[id] = Position(offerAmount, collateralValue, deadline, true);
     }
 
     function updateCollateralValue(uint256 id, uint256 value) external {
         positions[id].collateralValue = value;
     }
 
     function liquidate(uint256 id, uint256 nowTs) external {
         Position storage p = positions[id];
         require(p.active, "inactive");
-        // @> VULN: liquidation is time-only; no unhealthy-position path exists.
-        require(nowTs >= p.deadline, "deadline");
+        // FIX: also liquidatable during the term once the debt exceeds 85% of the collateral value.
+        require(nowTs >= p.deadline || p.offer * 10_000 > p.collateralValue * 8_500, "healthy");
         p.active = false;
     }
```

**Why it stops the exploit.** The bad debt starts with a 1,800 loan against a 2,000 appraisal, a
90% loan-to-value. The patched `pawn()` caps the loan at 1,600 (80%), so the call reverts with
`LTV too high` and `run()` reverts with it: no position is opened, nothing is lent and the 200 of
bad debt never appears. A loan inside the cap whose collateral later falls far enough that the
debt passes 85% of it (1,600 against 1,800) can now be liquidated before the deadline, while the
collateral still covers the principal.

**Provenance.** Shieldify's recommendations A (enforce a maximum LTV on-chain at origination) and
B (health-factor liquidation during the term). Shiny acknowledged the finding and shipped no fix
(status Acknowledged in the [report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Shiny-Security-Review.md)),
so the patch implements the recommendation. In this reduction `collateralValue` stands for the
valuation an on-chain oracle would supply (the model has no oracle contract;
`updateCollateralValue` plays the price feed), so both checks use it. The 80% cap and the 85%
liquidation threshold are illustrative parameters; the recommendation's staleness checks and
decimals normalization have no counterpart in the model.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64681-h-01-protocol-insolvency-risk-lack-on-chain-oracle.sol](patch/src/test/64681-h-01-protocol-insolvency-risk-lack-on-chain-oracle.sol);
[test/64681-h-01-protocol-insolvency-risk-lack-on-chain-oracle_patch.sol](test/64681-h-01-protocol-insolvency-risk-lack-on-chain-oracle_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_underwater_pawn_cannot_liquidate_before_deadline` (control, original code) | PASS: 1,800 lent against 2,000, early liquidation at 500 reverts, bad debt 200 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `LTV too high`; no position opened, bad debt 0 |
| `test_patched_conservativeLoanStillWorks` (functionality) | PASS: 1,600 against 2,000 originates; early liquidation of the healthy loan reverts with `healthy`; liquidation at the deadline works |
| `test_patched_unhealthyLoanLiquidatableBeforeDeadline` (functionality) | PASS: collateral falls to 1,800, the 1,600 loan is liquidated at 500 with bad debt 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed Pawn. "Go to the fix" stops on the `pawn()` call that is now refused.

## How to reproduce

```bash
cd evm-hack-registry/64681-h-01-protocol-insolvency-risk-lack-on-chain-oracle_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding #64681](https://github.com/Auditware/AuditVault/blob/main/findings/64681-h-01-protocol-insolvency-risk-due-to-lack-of-on-chain-oracle.md)
- [Shieldify Shiny review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Shiny-Security-Review.md)
- [Synthetic test](test/64681-h-01-protocol-insolvency-risk-lack-on-chain-oracle.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Shiny-Security-Review.md*

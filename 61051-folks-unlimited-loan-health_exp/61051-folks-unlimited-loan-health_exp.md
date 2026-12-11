# Folks Finance loan-health underestimation — AuditVault 61051

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61051.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/logic/liquidation-logic · vuln/arithmetic/precision-loss

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 61051 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/61051-folks-unlimited-loan-health.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

The health calculation overstates collateral capacity and permits an outsized loan for a minimal deposit.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/61051-folks-unlimited-loan-health.sol](test/61051-folks-unlimited-loan-health.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Ignore zero-amount collateral deposits so each collateral pool is counted once.** In the
reduced model the over-count is `deposit * 1000` in `getLoanLiquidity()`; the patched function
returns `deposit`. Nothing else changes: same storage layout, same function signature, same line.
In the real code the fix sits where the duplicates are created: `UserLoanLogic.increaseCollateral`
returns early when the deposit's `fAmount` is 0. This is the fix Folks Finance shipped
([commit cb55809, PR #204 "fix: handle zero deposits and zero borrows"](https://github.com/Folks-Finance/folks-finance-xchain-contracts/commit/cb55809a6f2b30dccade1f295e11a57ac38cfacd)).

```diff
 contract Vulnerable {
-    uint256 public deposit = 1; uint256 public debt = 100; function getLoanLiquidity() external view returns (uint256) { return deposit * 1000; }
+    uint256 public deposit = 1; uint256 public debt = 100; function getLoanLiquidity() external view returns (uint256) { return deposit; } // FIX: zero-fAmount deposits no longer push duplicate colPools entries, so each collateral is counted once
 }
```

The real fix, as shipped:

```diff
     function increaseCollateral(LoanManagerState.UserLoan storage loan, uint8 poolId, uint256 fAmount) external {
+        // ignore increase by zero amount
+        if (fAmount == 0) return;
+
         // if the balance was prev zero, add pool to list of user loan collaterals
         if (loan.collaterals[poolId].balance == 0) loan.colPools.push(poolId);
 
         loan.collaterals[poolId].balance += fAmount;
     }
```

**Why it stops the exploit.** In the report a 1 wei deposit rounds down to 0 fAmount. The pool's
balance stays 0, so every such deposit pushes the pool into `loan.colPools` again; the first
real deposit then pushes it once more. `getLoanLiquidity` loops over `colPools` and adds the
pool's whole balance for every entry, so 10 dust deposits plus 1 ETH count as 11 ETH of
collateral (the report borrows 7.5 ETH against 1 ETH). With the early return a zero-fAmount
deposit changes nothing, the pool is listed once, and its balance is counted once. The model
hard-codes the over-count as `deposit * 1000`; patched, the 1-unit deposit is worth 1, which
does not cover the 100-unit loan, so `success` stays false.

**Provenance.** The fix is Folks Finance's own (linked above); the same commit also ignores
zero-amount borrows and rejects a zero repaid balance in liquidations, which are not part of
this finding. The reduced model has no deposit path and no `colPools` array, so the patch applies
the fix's effect, the collateral counted once, on the model's `getLoanLiquidity` line.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61051-folks-unlimited-loan-health.sol](patch/src/test/61051-folks-unlimited-loan-health.sol);
[test/61051-folks-unlimited-loan-health_patch.sol](test/61051-folks-unlimited-loan-health_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: a 1-unit deposit is valued at 1000 and covers the 100-unit loan |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: the deposit is valued at 1; `success` is false |
| `test_patched_realCollateralStillBacksLoan` (functionality) | PASS: 250 of collateral backs the 100 loan, 100 is exactly collateralized, 99 is not; 1e30 is not scaled |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops where `bug.getLoanLiquidity()`
returns to `attack()` with 1 instead of 1000.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61051.md
- Original report: https://github.com/immunefi-team/Past-Audit-Competitions/blob/main/Folks%20Finance/Boost%20_%20Folks%20Finance%2033816%20-%20%5BSmart%20Contract%20-%20Critical%5D%20Attacker%20can%20get%20unlimited%20loan%20for%20some%20minimum%20deposit%20due%20to%20the%20incorrect%20calculation%20of%20user%20health%20in%20getLoanLiquidity.md
- Synthetic reduction: test/61051-folks-unlimited-loan-health.sol (local reduction)

*Reference: [AuditVault finding 61051](https://github.com/Auditware/AuditVault/blob/main/findings/61051.md)*

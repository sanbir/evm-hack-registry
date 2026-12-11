# Folks Finance mixes stable and variable debt — AuditVault 61091

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61091.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/logic/liquidation-logic · vuln/logic/incorrect-state-transition

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 61091 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/61091-folks-liquidation-mixing.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

Liquidation merges stable debt into the variable bucket, changing the borrower’s debt semantics.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/61091-folks-liquidation-mixing.sol](test/61091-folks-liquidation-mixing.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Refuse a liquidation that would push stable debt into a bucket with an outstanding variable balance.**
`liquidate()` gains one check: while `variableBorrow` still has an outstanding balance it reverts
with `BorrowTypeMismatch()` instead of folding the stable debt into it. That is the only change:
the storage layout, the `liquidate()` signature and the `Exploit` are as before. This is the model
of the fix Folks Finance shipped in
[commit 5ca1ef4](https://github.com/Folks-Finance/folks-finance-xchain-contracts/commit/5ca1ef4142f7c92f78ef661c602669e7c9a38e16)
("fix: cannot mix borrows when liquidating (#223)").

```diff
 contract Vulnerable {
-    uint256 public stableBorrow = 40; uint256 public variableBorrow = 60; function liquidate() external { variableBorrow += stableBorrow; stableBorrow = 0; }
+    uint256 public stableBorrow = 40; uint256 public variableBorrow = 60; error BorrowTypeMismatch(); function liquidate() external { if (variableBorrow > 0) revert BorrowTypeMismatch(); variableBorrow += stableBorrow; stableBorrow = 0; } // FIX: check the destination's outstanding balance
 }
```

**Why it stops the exploit.** The attack's only step is `bug.liquidate()`, which on the original
code moves the 40 of stable debt into the variable bucket (40/60 becomes 0/100). On the patched
code the receiving bucket still owes 60, so the call reverts with `BorrowTypeMismatch()`, `attack()`
is rolled back, `success` stays false and the debt stays split: 40 stable, 60 variable.

**Provenance.** The finding (Immunefi Boost report 34190, by zarkk) shows that
`LiquidationLogic.prepareLiquidation` only rejected a stable/variable mix when
`liquidatorLoanBorrow.amount > 0`. A liquidated borrower can have `amount == 0` while `balance`
(principal plus accrued interest) is still non-zero, so the check is skipped and the two borrow
types end up in one `UserLoanBorrow`. Folks Finance's commit 5ca1ef4 changes the condition to
`liquidatorLoanBorrow.balance > 0`:

```diff
-        if (liquidatorLoanBorrow.amount > 0 && isViolatorStableBorrow != isLiquidatorStableBorrow)
+        if (liquidatorLoanBorrow.balance > 0 && isViolatorStableBorrow != isLiquidatorStableBorrow)
             revert BorrowTypeMismatch(loansParams.violatorLoanId, loansParams.liquidatorLoanId, borrPoolId);
```

The reduced model has no `amount`/`balance` split and always moves stable debt into the variable
bucket (the types always differ), so the shipped condition becomes "the receiving bucket's
outstanding balance is non-zero". The generic Remediation section above does not describe this fix.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61091-folks-liquidation-mixing.sol](patch/src/test/61091-folks-liquidation-mixing.sol);
[test/61091-folks-liquidation-mixing_patch.sol](test/61091-folks-liquidation-mixing_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: after `attack()` the debt is 0 stable / 100 variable |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `attack()` reverts with `BorrowTypeMismatch()`; debt stays 40 stable / 60 variable, `success` is false |
| `test_patched_liquidationIntoEmptyBucketWorks` (functionality) | PASS: with no outstanding balance in the receiving bucket the liquidation moves the full 40 (0 / 40) |
| `test_patched_smallOutstandingBalanceStillBlocks` (functionality) | PASS: an outstanding balance of 1 is enough to revert; nothing moves |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `bug.liquidate()` call that now
reverts with `BorrowTypeMismatch()`.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61091.md
- Original report: https://github.com/immunefi-team/Past-Audit-Competitions/blob/main/Folks%20Finance/Boost%20_%20Folks%20Finance%2034190%20-%20%5BSmart%20Contract%20-%20Critical%5D%20Liquidated%20users%20can%20mix%20and%20manipulate%20stable%20and%20variable%20borrowings%20through%20exploitative%20liquidation%20process.md
- Synthetic reduction: test/61091-folks-liquidation-mixing.sol (local reduction)

*Reference: [AuditVault finding 61091](https://github.com/Auditware/AuditVault/blob/main/findings/61091.md)*

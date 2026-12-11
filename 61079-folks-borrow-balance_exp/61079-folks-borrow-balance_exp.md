# Folks Finance borrow balance omits interest — AuditVault 61079

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61079.md -->
<!-- date: 2025-01 -->

> **Vulnerability classes:** vuln/logic/incorrect-state-transition · vuln/arithmetic/precision-loss

> **Reproduction:** Fully local synthetic reduction. Run `forge test -vvv` in this folder; no live RPC is required.

## Key info

| Field | Value |
| --- | --- |
| Protocol | Audit finding 61079 |
| Impact | High |
| Loss | Reduced invariant reproduced; no live funds moved |
| Attacker EOA | Configured synthetic caller |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.attack()` call |
| Chain · block · date | Ethereum model · block 1 · synthetic |
| Bug class | See vulnerability-class tags above |
| Vulnerable contract | `Vulnerable` in `test/61079-folks-borrow-balance.sol` |
| Attack contract | `Exploit` |
| Compiler | Solidity 0.8.24 |
| Reproduction | Local reduced model |

## TL;DR

getLoanLiquidity reports only principal and drops accrued interest from the borrow balance.

## Background

The report identifies a state/accounting boundary that can be reached by an untrusted caller. This self-contained model keeps the relevant variables and call ordering while removing unrelated protocol dependencies.

## The vulnerable code

The minimized victim and attack contracts are in [test/61079-folks-borrow-balance.sol](test/61079-folks-borrow-balance.sol). The marked operation is executed by `Exploit.attack()` and asserted by the Foundry test.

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

**Grow the stable borrow balance by the accrued interest in getLoanLiquidity.** In the reduced
model the bug is `getLoanLiquidity` returning the bare `principal`; the patched view returns
`principal + interest`. Nothing else changes: same storage layout, same function signature, same
line. In the real `UserLoanLogic.calcStableBorrowBalance` the fix is an argument swap: the updated
stable interest index goes first and the loan's old index second, as `updateLoanBorrowInterests`
already does. This is the fix Folks Finance shipped
([xchain-contracts commit 919b2ec](https://github.com/Folks-Finance/xchain-contracts/commit/919b2ece3b6ebe05c37bf71189db568a45eba239)).

```diff
 contract Vulnerable {
-    uint256 public principal = 100; uint256 public interest = 25; function getLoanLiquidity() external view returns (uint256) { return principal; }
+    uint256 public principal = 100; uint256 public interest = 25; function getLoanLiquidity() external view returns (uint256) { return principal + interest; } // FIX: borrow balance grows by the accrued interest (new index / old index)
 }
```

The real fix, as shipped:

```diff
         uint256 stableBorrowInterestIndex = MathUtils.calcBorrowInterestIndex(
             loanInterestRate,
             loanInterestIndex,
             stableBorrowChangeDelta
         );
-        return balance.calcBorrowBalance(loanInterestIndex, stableBorrowInterestIndex);
+        return balance.calcBorrowBalance(stableBorrowInterestIndex, loanInterestIndex);
     }
```

**Why it stops the exploit.** `calcBorrowBalance(balance, new, old)` scales the balance by
`new / old`. With the indexes swapped it scaled by `old / new`, so the stable borrow balance that
`prepareLiquidation` compares with the collateral shrank as interest accrued, and a loan that was
really under-collateralised could revert with `OverCollateralizedLoan` instead of being
liquidated. The model stores the principal (100) and the interest accrued since the last update
(25). With the fix `getLoanLiquidity()` reports 125, which is not below the 125 the loan owes, so
the exploit's check fails and `success` stays false.

**Provenance.** The report (Immunefi Boost, Folks Finance #34122) recommends calling
`calcBorrowBalance` with the updated index first, like `updateLoanBorrowInterests`. Folks Finance
shipped exactly that one-line change in `xchain-contracts` commit `919b2ec` ("fix: stable borrow
balance increases (#220)"), together with regression tests. The reduced model has no interest
indexes, so the swap reduces to adding the accrued interest to the principal.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/61079-folks-borrow-balance.sol](patch/src/test/61079-folks-borrow-balance.sol);
[test/61079-folks-borrow-balance_patch.sol](test/61079-folks-borrow-balance_patch.sol) runs the
same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `getLoanLiquidity()` reports 100 while the loan owes 125 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `getLoanLiquidity()` reports 125; `success` is false |
| `test_patched_borrowBalanceIncludesInterest` (functionality) | PASS: the balance is principal + interest (125), never below the principal; collateral worth 110 now counts as under-collateralised |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contract. "Go to the fix" stops on the `bug.getLoanLiquidity()`
call in `attack()`, which now returns 125.

## How to reproduce

```bash
forge test -vvv
```

## Sources
- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61079.md
- Original report: https://github.com/immunefi-team/Past-Audit-Competitions/blob/main/Folks%20Finance/Boost%20_%20Folks%20Finance%2034122%20-%20%5BSmart%20Contract%20-%20High%5D%20Wrong%20borrow%20balance%20calculation%20in%20the%20getLoanLiquidity%20function.md
- Synthetic reduction: test/61079-folks-borrow-balance.sol (local reduction)

*Reference: [AuditVault finding 61079](https://github.com/Auditware/AuditVault/blob/main/findings/61079.md)*

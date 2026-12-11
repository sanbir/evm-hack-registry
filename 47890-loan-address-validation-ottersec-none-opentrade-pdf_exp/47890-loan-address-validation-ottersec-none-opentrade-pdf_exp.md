# OpenTrade: initiateRollover trusts an arbitrary prior loan

> **Vulnerability classes:** `vuln/input-validation/missing` · `vuln/logic/missing-validation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/47890-loan-address-validation-ottersec-none-opentrade-pdf.md -->
<!-- date: 2023-09 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 USDC moves from the pool to the controller's loan. The active loan was only 110 |
| **Vulnerable contract** | `Pool.initiateRollover` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2023-09 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | priorLoan is not the active loan |

## TL;DR

`initiateRollover` is `onlyPoolController` and passes `priorLoan` into `calculateRollover` with no check. That function adds `principal()` and `interest()` from whatever address it was given. The active loan would report 110. The controller passes a contract whose `principal()` is the pool's token balance. The pool transfers 1000 USDC to the controller's new loan and is left empty.

## The vulnerable code

```solidity
function initiateRollover(address loan, address priorLoan) external onlyPoolController {
    (assetsFromPriorToNextLoan) = calculateRollover(priorLoan); // @> VULN: priorLoan is not required to be the active loan
    liquidity.transfer(loan, assetsFromPriorToNextLoan);
}
```

OtterSec's patch requires `priorLoan == activeLoan` before the call.

## Root cause

`calculateRollover` trusts the loan for the numbers that size a token transfer. The only caller gate is the pool controller. The controller is supposed to roll the active loan, not to choose the oracle for how much cash leaves the pool. Without the equality check, the controller picks both the number and the recipient.

## Preconditions

- The pool holds 1000 of the liquidity asset.
- The active loan's principal plus interest is 110.
- The caller is the pool controller and can deploy a contract with `principal()` and `interest()`.

## Attack walkthrough

1. Read the honest rollover: 110.
2. Call `initiateRollover(adminLoan, fakeLoan)`.
3. `fakeLoan.principal()` returns `token.balanceOf(pool)`, which is 1000. Interest is 0.
4. The pool transfers 1000 to `adminLoan`.
5. The pool balance is 0. The excess over the honest figure is 890.

## Diagrams

```mermaid
flowchart TD
    A["Pool holds 1000 and the active loan is 110"] --> B["Controller calls initiateRollover with a fake priorLoan"]
    B --> C["VULN calculateRollover reads principal from that address"]
    C --> D["Fake principal equals the pool balance"]
    D --> E["Pool transfers 1000 to the controller's loan"]
    E --> F["Lenders' cash is gone and the honest figure was 110"]
```

## Impact

Lenders' 1000 USDC is pulled out in one call. A rollover that passes the real active loan moves 110 and leaves 890 in the pool. The controller is a privileged role, and the missing check is what turns that role into an unbounded withdrawal.

## Remediation

Require `priorLoan == activeLoan` (and the destination loan to be the requested loan) before `calculateRollover`, as in the OtterSec patch.

## Fix

**Require priorLoan to be the pool's active loan before rolling it over.** `initiateRollover()`
now checks `priorLoan == activeLoan` before `calculateRollover()` reads `principal()` and
`interest()` from it. Nothing else changes: same storage layout, same external interface.

```diff
     function initiateRollover(address loan, address priorLoan) external onlyPoolController {
         uint256 assetsFromPriorToNextLoan;
-        (assetsFromPriorToNextLoan) = calculateRollover(priorLoan); // @> VULN: priorLoan is not required to be the active loan
+        require(priorLoan == activeLoan, "Pool: invalid loan"); // FIX: only the pool's active loan can be rolled over
+        (assetsFromPriorToNextLoan) = calculateRollover(priorLoan);
 
         liquidity.transfer(loan, assetsFromPriorToNextLoan);
         assetsMoved = assetsFromPriorToNextLoan;
```

**Why it stops the exploit.** The attack needs `calculateRollover()` to read its numbers from the
controller's `FakeLoan`, whose `principal()` returns the pool's whole balance. With the check,
`initiateRollover(ADMIN_LOAN, fake)` reverts with `Pool: invalid loan` before that read, because
`fake` is not the active `HonestLoan`. The revert unwinds `run()`: the pool keeps all 1000 USDC and
the controller's loan receives 0. Rolling the real active loan still moves exactly 110.

**Provenance.** OtterSec's recommendation is
`require(loan == requestedLoan && priorLoan == activeLoan, "Pool: invalid loan")`. The finding
says OpenTrade fixed it in commit `e20b41a`; that repository is not public, so the shipped diff
could not be checked. The patch adopts the `priorLoan == activeLoan` half, which removes the
root cause of this bug (the pool trusting an arbitrary contract for the transfer amount). The
PoC's reduced `Pool` has no `requestedLoan` state, so the destination check is left out rather
than adding new state.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/47890-loan-address-validation-ottersec-none-opentrade-pdf.sol](patch/src/test/47890-loan-address-validation-ottersec-none-opentrade-pdf.sol);
[test/47890-loan-address-validation-ottersec-none-opentrade-pdf_patch.sol](test/47890-loan-address-validation-ottersec-none-opentrade-pdf_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fake_prior_loan_drains_the_pool` (control, original code) | PASS: 1000 USDC moved to the controller's loan, pool left at 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Pool: invalid loan`; pool keeps 1000 USDC, controller's loan gets 0 |
| `test_patched_directFakeRolloverReverts` (fake loan passed directly) | PASS: reverts with `Pool: invalid loan`, pool keeps 1000 USDC |
| `test_patched_activeLoanRolloverStillWorks` (functionality) | PASS: rolling the active loan moves 110, 890 stays in the pool |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the active-loan check that now reverts.

## How to reproduce

```bash
cd 47890-loan-address-validation-ottersec-none-opentrade-pdf_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/47890-loan-address-validation-ottersec-none-opentrade-pdf.md
- OpenTrade: https://www.open-trade.io/
- Fix noted in the finding: commit `e20b41a`

# Regnum Aurum: anyone can pull a FeeCollector allowance

> **Vulnerability classes:** `vuln/access-control/missing-auth` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66189-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize.md -->
<!-- date: 2025-05 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 1000 USDC pulled from a victim who only approved an insurance fee |
| **Vulnerable contract** | `FeeCollector.collectFee` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `collectFee` transferFroms an arbitrary target with no caller check |

## TL;DR

`borrowWithInsurance` requires the user to approve the insurance fee to `FeeCollector` before the pool will borrow. `collectFee` is public. It checks the fee type and the token, then `transferFrom`s `target` for `amount`. An attacker names the victim as `target` and takes the whole allowance. The victim has not borrowed. Their 1000 USDC balance is now in the collector.

## The vulnerable code

```solidity
function collectFee(address token, address target, uint256 amount, bytes32 feeType) external returns (bool) {
    if (amount == 0 || amount > MAX_FEE_AMOUNT) revert InvalidFeeAmount();
    if (feeTypes[feeType] == bytes32(0)) revert FeeTypeDoesNotExist();
    if (!isTokenSupported[token]) revert TokenNotSupported();
    MockUSDC(token).transferFrom(target, address(this), amount); // @> VULN
    collected[token] += amount;
    return true;
}
```

The report's fix is to stop requiring a standing allowance and to pull the fee inside `borrowWithInsurance`, the way lending fees are pulled.

## Root cause

The allowance is granted to the collector, and the collector will spend any target's allowance for any caller. Nothing binds `msg.sender` to the lending pool or to `target`.

## Preconditions

- USDC is a supported token and `keccak256("INSURANCE_FEE")` is a registered fee type.
- The victim holds 1000 USDC and has approved FeeCollector for 1000 USDC, which is what the borrow path demands before it will run.
- The victim does not need to call `borrowWithInsurance`.

## Attack walkthrough

1. The victim approves FeeCollector for 1000 USDC.
2. The attacker calls `collectFee(usdc, victim, 1000, INSURANCE_FEE)`.
3. The token, amount, and fee-type checks pass. There is no caller check.
4. `transferFrom` moves 1000 USDC from the victim into FeeCollector. The allowance is spent.

## Diagrams

```mermaid
flowchart TD
    A["Victim approves FeeCollector for the insurance fee"] --> B["Attacker calls collectFee with the victim as target"]
    B --> C["VULN transferFrom pulls the victim with no caller check"]
    C --> D["Victim balance is 0 and the collector holds 1000 USDC"]
    C --> E["Fix pulls the fee inside borrow instead of a standing allowance"]
```

## Impact

The victim loses the full approved amount, here 1000 USDC, whether or not they ever borrow. The tokens sit in FeeCollector. A later borrow also fails the allowance check, because the allowance is already gone.

## Fix

**Let collectFee spend only the caller's own allowance.** `collectFee` reverts with a new
`TargetNotCaller` error unless `target == msg.sender`. The rest of the function, the storage
layout and the external interface are unchanged.

```diff
     error InvalidFeeAmount();
     error FeeTypeDoesNotExist();
     error TokenNotSupported();
+    error TargetNotCaller();
```

```diff
         if (amount == 0 || amount > MAX_FEE_AMOUNT) revert InvalidFeeAmount();
         if (feeTypes[feeType] == bytes32(0)) revert FeeTypeDoesNotExist();
         if (!isTokenSupported[token]) revert TokenNotSupported();
-        MockUSDC(token).transferFrom(target, address(this), amount); // @> VULN: no caller check. Anyone can pull target's allowance. FIX: only the lending pool may collect, inside the borrow.
+        if (target != msg.sender) revert TargetNotCaller(); // FIX: the collector only spends the caller's own allowance.
+        MockUSDC(token).transferFrom(target, address(this), amount);
         collected[token] += amount;
         return true;
     }
```

**Why it stops the exploit.** The attack calls `collectFee(USDC, victim, 1000, INSURANCE_FEE)`
from the exploit contract. The token, amount and fee-type checks still pass, but `target` (the
victim) is not `msg.sender`, so `collectFee` reverts with `TargetNotCaller` before `transferFrom`
runs and `run()` reverts with it. FeeCollector receives 0 USDC. When the same call is made
against the funded and approved victim, the victim keeps all 1000 USDC and the 1000 allowance.

**Provenance.** The audit's recommendation is to stop asking users to pre-approve FeeCollector:
`borrowWithInsurance` should pull the fee from the user itself, the way `_collectLendingFee`
does. This PoC models only FeeCollector, so the patch applies the collector half of that design.
Only the payer (in the protocol, the lending pool after it has pulled the fee from the borrower)
can have its allowance spent. The protocol's repository is private and the 2025-05-06 report
is no longer in `pashov/audits`, so the shipped fix could not be checked. In Pashov's later public
review of the same codebase (2025-11-27), the pool approves FeeCollector and calls `collectFee`
with `target = address(this)`, which this check allows. An owner or lending-pool role check
would not block this model, because the `Exploit` deploys FeeCollector itself.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66189-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize.sol](patch/src/test/66189-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize.sol);
[test/66189-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize_patch.sol](test/66189-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_collectFee_pulls_victim_allowance` (control, original code) | PASS: victim balance 0, FeeCollector holds 1000 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `TargetNotCaller`; FeeCollector gets 0. A direct pull from the approved victim also reverts: victim keeps 1000 USDC and the 1000 allowance |
| `test_patched_poolPaysInsuranceFee` | PASS: a pool pulls a 50 USDC fee from the borrower and pays it to FeeCollector from its own balance. The borrower has 950 left, FeeCollector has 50 booked, and the borrower never approved FeeCollector |
| `test_patched_selfPaymentAndChecksStillWork` | PASS: a payer pays its own 10 USDC fee directly; the zero-amount and unknown-fee-type checks still revert |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed collector. "Go to the fix" stops on the new caller check in
`collectFee`, which reverts.

## How to reproduce

```bash
cd 66189-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize_exp
forge test -vv
```

`test_collectFee_pulls_victim_allowance` asserts the victim's balance is 0 and the collector holds 1000 USDC.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66189-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md

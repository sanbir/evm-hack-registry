# Regnum Aurum: anyone can pull a FeeCollector allowance

> **Vulnerability classes:** `vuln/access-control/missing-auth` · `vuln/logic/missing-check`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/66368-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize.md -->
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

This is the same `FeeCollector.collectFee` bug as AuditVault 66189, filed again under id 66368. `borrowWithInsurance` tells the user to approve the insurance fee to the collector. `collectFee` is public and pulls `target` for `amount`. The attacker names the victim and takes 1000 USDC. The victim never borrows.

## The vulnerable code

```solidity
MockUSDC(token).transferFrom(target, address(this), amount); // @> VULN
```

Pull the fee inside `borrowWithInsurance` instead of leaving a standing allowance that any caller can spend.

## Root cause

The allowance is granted to the collector, and the collector spends it for any caller. The fee-type and supported-token checks do not restrict `msg.sender`.

## Preconditions

- USDC is supported and the insurance fee type is registered.
- The victim has approved FeeCollector for 1000 USDC.

## Attack walkthrough

1. The victim approves 1000 USDC to FeeCollector.
2. The attacker calls `collectFee` with the victim as `target` and `keccak256("INSURANCE_FEE")`.
3. `transferFrom` moves the 1000 USDC into the collector.
4. The victim's balance is 0 and the allowance is spent.

## Diagrams

```mermaid
flowchart TD
    A["Victim approves FeeCollector for the insurance fee"] --> B["Attacker calls collectFee with the victim as target"]
    B --> C["VULN transferFrom pulls the victim with no caller check"]
    C --> D["Victim balance is 0 and the collector holds 1000 USDC"]
```

## Impact

The victim loses 1000 USDC that they approved for a fee they were never charged. The tokens are held by FeeCollector. The same allowance cannot be used for the borrow that prompted it.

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
review of the same codebase (2025-11-27), `claimProtocolFees` approves FeeCollector and calls `collectFee`
with `target = address(this)`, which this check allows. An owner or lending-pool role check
would not block this model, because the `Exploit` deploys FeeCollector itself. Finding 66189 is the
same bug filed under another id and carries the same patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/66368-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize.sol](patch/src/test/66368-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize.sol);
[test/66368-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize_patch.sol](test/66368-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize_patch.sol)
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
cd 66368-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize_exp
forge test -vv
```

`test_collectFee_pulls_victim_allowance` asserts the victim's balance is 0 and the collector holds 1000 USDC.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/66368-h-27-unrestricted-feecollectorcollectfee-enables-unauthorize.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/RegnumAurum-security-review_2025-05-06.md

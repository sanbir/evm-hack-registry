# Sushi Furo vesting — stopVesting pays the owner the 1000 already claimed

> **Vulnerability classes:** vuln/logic/reward-calculation · vuln/logic/incorrect-state-transition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/19587-miscalculation-of-the-returnable-amount-of-tokens-sigmaprime.md -->
<!-- date: 2023-06 -->

## Key info

| | |
|---|---|
| **Protocol** | Sushi Furo vesting |
| **Finding** | Sigma Prime, AuditVault 19587 |
| **Vulnerable code** | `Vesting.stopVesting` return amount |
| **Harm** | Owner is paid 1000 VEST that the recipient already claimed, taken from the next vest |
| **Chain** | local synthetic |

## TL;DR

This is `stopVesting`, not `cancelStream`. The schedule is 4 steps of 250, fully vested, and the recipient has claimed all 1000. `canClaim` is 0, so `returnAmount` is `1000 - 0`. The owner is paid the claimed tokens again. The 1000 comes out of the next vest's balance. The control subtracts `amountVested` instead of `canClaim` and returns 0, leaving the 1000 in the contract.

## The vulnerable code

```solidity
uint256 canClaim = _balanceOf(v) - v.claimed;
// @> VULN: canClaim is 0 after a full claim, so returnAmount is the whole schedule again
uint256 returnAmount = (v.cliffAmount + (v.steps * v.stepAmount)) - canClaim;
```

The control is `returnAmount = (cliffAmount + steps * stepAmount) - amountVested`.

## Root cause

`canClaim` is what the recipient could still take, not what has vested. Once the recipient has claimed everything, `canClaim` is 0 and subtracting it from the full schedule returns the full schedule. The tokens for that schedule are already gone, so the transfer spends whatever else the contract holds.

## Preconditions

The vest ended at the current timestamp, so it is fully vested without a time warp. Cliff is 0, steps are 4, step amount is 250e18, claimed is 1000e18. The contract's token balance is the next vest's 1000e18.

## Attack walkthrough

1. Open the fully claimed vest.
2. Fund the contract with the next vest's 1000e18.
3. `stopVesting` sets `returnAmount` to 1000e18 and transfers it to the owner.
4. The contract balance is 0. The owner forwards the 1000e18.

## Diagrams

```mermaid
flowchart TD
    A["Vest of 1000 is fully claimed"] --> B["canClaim is 0"]
    B --> C["VULN: returnAmount is 1000 minus 0"]
    C --> D["Owner is paid 1000 again"]
    D --> E["Next vest's 1000 is gone"]
```

## Impact

The owner receives 1000e18 that the recipient already claimed. The next vest cannot pay its beneficiary. The control returns 0 and the 1000e18 stays in the contract.

## Remediation

Subtract `amountVested` (`_balanceOf`) rather than `canClaim`. Sigma Prime records the fix in PR 17.

## Fix

**Subtract the vested amount when computing the owner's return.** `stopVesting` sets `returnAmount` to the schedule total minus `_balanceOf` (`amountVested`). Storage layout and the external interface stay the same. This is the return formula Sushi shipped in [Furo PR 17](https://github.com/sushiswap/furo/pull/17) ([commit 306f09f](https://github.com/sushiswap/furo/commit/306f09ffb81fba322f5c8dc1269033289586f5db)).

```diff
     function stopVesting() external {
         Vest memory v = vest;
-        uint256 canClaim = _balanceOf(v) - v.claimed;
-        // @> VULN: canClaim is 0 after a full claim, so returnAmount is the whole schedule again
-        uint256 returnAmount = (v.cliffAmount + (v.steps * v.stepAmount)) - canClaim;
+        uint256 amountVested = _balanceOf(v);
+        // FIX: subtract the vested amount, not the still-claimable remainder
+        uint256 returnAmount = (v.cliffAmount + (v.steps * v.stepAmount)) - amountVested;
         token.transfer(v.owner, returnAmount);
         returnAmountPaid = returnAmount;
     }
```

**Why it stops the exploit.** The vest is 4 steps of 250, fully vested, and `claimed` is already 1000. `amountVested` is 1000, so `returnAmount` is 0 and the owner transfer moves nothing. `run()` still requires `returnAmountPaid` to be 1000, so it reverts with `returned the claimed 1000`. The mint of the next vest's 1000 rolls back and the sink stays at 0.

**Provenance.** Sigma Prime SSAF-04 recommends `amountVested = _balanceOf(vest)`, `canClaim = amountVested - vest.claimed`, and `returnAmount = (cliffAmount + steps * stepAmount) - amountVested`. Sushi shipped that formula in PR 17, commit `306f09f`, in the same commit as the SSAF-03 rename of the amount fields to BentoBox shares. The shipped `stopVesting` still pays `canClaim` to the recipient and pays `returnShares` to the owner. This PoC is amount-denominated and stores `claimed` on the vest with no separate recipient, so the patch keeps the amount field names and changes only the `returnAmount` formula. `VestingFixed`, the file's control, is unchanged.

**Verified with Foundry.** The patched copy is
[patch/src/test/19587-miscalculation-of-the-returnable-amount-of-tokens-sigmaprime.sol](patch/src/test/19587-miscalculation-of-the-returnable-amount-of-tokens-sigmaprime.sol).
[test/19587-miscalculation-of-the-returnable-amount-of-tokens-sigmaprime_patch.sol](test/19587-miscalculation-of-the-returnable-amount-of-tokens-sigmaprime_patch.sol)
runs the same `Exploit` against it. The control is the original
[test/19587-miscalculation-of-the-returnable-amount-of-tokens-sigmaprime_exp.sol](test/19587-miscalculation-of-the-returnable-amount-of-tokens-sigmaprime_exp.sol).

```bash
cd ~/RustroverProjects/audits/evm-hack-registry/19587-miscalculation-of-the-returnable-amount-of-tokens-sigmaprime_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_stopVesting_pays_claimed_amount_again` (control, original code) | PASS: `returnAmountPaid` is 1000e18, the sink receives 1000e18, the vesting contract is left empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `returned the claimed 1000`; sink, owner, and vesting balances stay 0. A finished vest opened after that returns 0 and keeps the next 1000e18 |
| `test_patched_stopVestingReturnsOnlyUnvested` (honest `stopVesting`) | PASS: an unvested schedule returns 1000e18 to the owner; a finished schedule returns 0 when `claimed` is 1000e18 and when `claimed` is 250e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `stopVesting`. "Go to the fix" stops on the line that sets `returnAmount` to the schedule total minus `amountVested`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/19587-miscalculation-of-the-returnable-amount-of-tokens-sigmaprime.md
- Sigma Prime report: https://github.com/sigp/public-audits/blob/master/reports/sushi/auction-maker-furo/review.pdf
- Audited commit: Sushi `a5d8d50`

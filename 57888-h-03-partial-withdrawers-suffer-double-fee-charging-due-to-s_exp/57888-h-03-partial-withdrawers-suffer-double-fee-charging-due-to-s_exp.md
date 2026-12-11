# Harmonix: a second partial redeem charges the original fee again

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57888-h-03-partial-withdrawers-suffer-double-fee-charging-due-to-s.md -->
<!-- date: 2025-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Harmonix Finance, Hyperliquid fund |
| **Finding** | Shieldify H-03, AuditVault 57888 |
| **Vulnerable code** | `redeem` fee product, fed by `_updateUserWithdrawal` |
| **Harm** | Two half redeems of a 100 fee charge 50 and then 100. The fair total is 100. The extra fee is 50 |
| **Chain** | local synthetic |

## TL;DR

`_updateUserWithdrawal` reduces shares and `withdrawAmount` but writes `managementFee` back unchanged. The redeem fee is `(sharesOut * managementFee) / shares`. The first 500 of 1000 shares correctly costs 50 of a 100 fee. The stored fee is still 100 and the remaining shares are 500, so the second 500 costs 100. The fee receiver takes 150. The corrected update subtracts the fee it just charged, and the same two redeems cost 50 and 50.

## The vulnerable code

```solidity
uint256 gross = (userWithdraw.withdrawAmount * sharesOut) / userWithdraw.shares;
// @> VULN: managementFee is still the original full fee, so the next partial charges it again
lastFee = (sharesOut * userWithdraw.managementFee) / userWithdraw.shares;
```

`_updateUserWithdrawal` then stores `userWithdraw.managementFee` without subtracting `lastFee`. The fix subtracts the fee from `managementFee` before the write.

## Root cause

The fee stored at withdrawal open is the fee for the whole share balance. Each partial redeem treats that number as if it still belonged to the shares that remain. Cutting the shares in half without cutting the fee doubles the fee per share. The second half therefore costs as much as the original whole.

## Preconditions

The open withdrawal has 1000 shares, 1000 assets, and `managementFee` of 100 ether. The fund holds 1000 ether. The user redeems 500 and then 500 in the same transaction. `run()` does not warp.

## Attack walkthrough

1. The fund is minted 1000 and the withdrawal is seeded with a fee of 100.
2. The first `redeem(500)` computes `500 * 100 / 1000 = 50` and pays the user `500 - 50`.
3. The update writes shares 500 and the same management fee of 100.
4. The second `redeem(500)` computes `500 * 100 / 500 = 100` and pays the user `500 - 100`.
5. The fee receiver holds 150. The extra above the original 100 is 50.

The control subtracts each charged fee from `managementFee`. The second redeem computes `500 * 50 / 500 = 50`. The receiver holds 100.

## Diagrams

```mermaid
flowchart TD
    A["Withdrawal fee stored as 100 for 1000 shares"] --> B["First redeem of 500 charges 50"]
    B --> C["Update keeps managementFee at 100"]
    C --> D["VULN: second redeem multiplies the original fee"]
    D --> E["Second charge is 100 instead of 50"]
    E --> F["Fee receiver holds 150"]
    F --> G["Control reduces the stored fee and charges 100 in total"]
```

## Impact

A user who leaves in two halves pays 150 of fees on a position whose fee was 100. The extra 50 is taken by the fee receiver. Each further partial, while any shares remain, prices the fee off the original amount rather than the amount still owed.

## Fix

**Subtract the charged fee from the stored managementFee on each partial redeem.** `_updateUserWithdrawal`
gains one line: before it cuts `shares`, it takes the redeemed shares' part of `managementFee` out of the
stored fee, using the same product `redeem` charges. The stale `@> VULN` comment and the "managementFee is
not reduced" note are reworded or dropped. The storage layout, the interface and the fee formula in
`redeem` are unchanged.

```diff
     function redeem(uint256 sharesOut) external returns (uint256 fee) {
         WithdrawData memory userWithdraw = withdrawals[msg.sender];
         uint256 gross = (userWithdraw.withdrawAmount * sharesOut) / userWithdraw.shares;
-        // @> VULN: managementFee is still the original full fee, so the next partial charges it again
+        // managementFee is the fee still owed by the remaining shares (FIX: reduced in _updateUserWithdrawal)
         lastFee = (sharesOut * userWithdraw.managementFee) / userWithdraw.shares;

-    // Quoted _updateUserWithdrawal. managementFee is not reduced.
     function _updateUserWithdrawal(
         address user,
         WithdrawData memory userWithdraw,
         uint256 _shares,
         uint256 withdrawAmount
     ) internal {
         userWithdraw.withdrawAmount -= withdrawAmount;
+        userWithdraw.managementFee -= (_shares * userWithdraw.managementFee) / userWithdraw.shares; // FIX: drop the fee just charged
         userWithdraw.shares -= _shares;
         withdrawals[user].withdrawAmount = userWithdraw.withdrawAmount;
         withdrawals[user].shares = userWithdraw.shares;
```

**Why it stops the exploit.** The double charge needs the stored fee to still be 100 when only 500
shares remain. With the fix the first `redeem(500)` charges 50 and the update stores `managementFee`
50 for the remaining 500 shares, so the second `redeem(500)` charges `500 * 50 / 500 = 50`. The run's
check that the stored fee was left at 100 (`require(feeLeftInStorage == FULL_FEE)`) reverts with
`stored fee was reduced`, and the whole run is rolled back: the fee receiver holds 0, not 150.
Replaying the same two halves by hand charges 50 + 50 = 100 and pays the user 900. Because the
subtraction uses the exact fee just charged, the last partial always takes whatever fee is left, so
rounding cannot charge more or less than the stored fee in total.

**Provenance.** Shieldify's recommendation for H-03 ([report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/HarmonixFinance-Hyperliquid-Security-Review.md)):
`_updateUserWithdrawal()` should adjust shares, withdrawal amount and fees in proportion to the
shares redeemed. The team answered "Fixed", but the fix-review commit (`9fd411c` in
`harmonixfi/core-contracts`) is in a repository that is no longer public. The later public release
([harmonixfi/core-smart-contract](https://github.com/harmonixfi/core-smart-contract/blob/main/contracts/vaults/hyperliquid/fundContract.sol))
no longer stores a fee on the withdrawal at all: management fees are taken over time by minting shares
in `harvestManagementFee`. That is a redesign, so the patch applies the recommendation as one line.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57888-h-03-partial-withdrawers-suffer-double-fee-charging-due-to-s.sol](patch/src/test/57888-h-03-partial-withdrawers-suffer-double-fee-charging-due-to-s.sol);
[test/57888-h-03-partial-withdrawers-suffer-double-fee-charging-due-to-s_patch.sol](test/57888-h-03-partial-withdrawers-suffer-double-fee-charging-due-to-s_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_secondPartialChargesTheFullFeeAgain` (control, original code) | PASS: fees 50 then 100, stored fee still 100, receiver holds 150 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `stored fee was reduced`, receiver holds 0; replayed by hand the halves cost 50 + 50, stored fee 50 in between, user gets 900 |
| `test_patched_partialRedeemsChargeTheFeeOnce` (functionality) | PASS: a full redeem still charges 100; 300 + 300 + 400 shares pay 30 + 30 + 40; a 3-share, 100 wei fee position pays exactly 100 wei over three redeems |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed fund. "Go to the fix" stops on the line in `_updateUserWithdrawal` that
subtracts the 50 just charged from the stored fee.

## How to reproduce

```bash
cd 57888-h-03-partial-withdrawers-suffer-double-fee-charging-due-to-s_exp
forge test -vv
```

`run()` does not warp. The control test charges 50 and then 50.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57888-h-03-partial-withdrawers-suffer-double-fee-charging-due-to-s.md
- Shieldify report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/HarmonixFinance-Hyperliquid-Security-Review.md
- Reviewed tree: https://github.com/harmonixfi/core-contracts/blob/f02157aba919dcdd4a1133669361224108c5caef/contracts/vaults/hyperliquid/fundContract.sol

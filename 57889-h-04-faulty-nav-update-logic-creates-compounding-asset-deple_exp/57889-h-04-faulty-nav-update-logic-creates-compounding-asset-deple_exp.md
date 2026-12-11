# Harmonix: NAV subtracts a fee that is already inside the withdrawal

> **Vulnerability classes:** vuln/logic/fee-calculation · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57889-h-04-faulty-nav-update-logic-creates-compounding-asset-deple.md -->
<!-- date: 2025-05 -->

## Key info

| | |
|---|---|
| **Protocol** | Harmonix Finance, Hyperliquid fund |
| **Finding** | Shieldify H-04, AuditVault 57889 |
| **Vulnerable code** | `FundContract._updateVaultState` |
| **Harm** | A 1000 withdrawal with a 100 fee drops NAV and assets by 1100. The fair drop is 1000. The vault is short 100 |
| **Chain** | local synthetic |

## TL;DR

`initiateWithdrawal` computes the management fee from `withdrawAmount` and does not subtract it. `_updateVaultState` then does `nav -= (withdrawAmount + feeAmount)`. The same fee is removed twice. Starting from NAV 10000, a 1000 withdrawal with a 100 fee leaves NAV 8900, and the contract also transfers the 1000 and the 100, so the asset balance is 8900. The fair accounting drops NAV by 1000 only and does not transfer the fee a second time. The control keeps that 100 in the vault.

## The vulnerable code

```solidity
withdrawPoolAmount = withdrawAmount;
// @> VULN: nav drops by withdrawAmount + feeAmount even though the fee is already inside withdrawAmount
nav = nav - (withdrawAmount + feeAmount);
```

The fix is `nav = nav - withdrawAmount`.

## Root cause

The gross withdrawal already contains the fee. Subtracting the fee again treats one outflow as two. Each withdrawal removes `feeAmount` of NAV that no asset movement in the fair model requires, and this reduction also pulls that amount out of the contract a second time. Repeating the withdrawal compounds the hole.

## Preconditions

NAV and the asset balance start at 10000 ether. The withdrawal is 1000 ether. The fee is `withdrawAmount / 10`, so 100 ether, and it is not removed from the 1000. `run()` does not warp.

## Attack walkthrough

1. The fund is filled to NAV 10000.
2. `withdraw(1000)` sets the fee to 100 and does not reduce the 1000.
3. `_updateVaultState` sets NAV to `10000 - 1000 - 100 = 8900`.
4. The user receives 1000 and the fee receiver receives 100.
5. The fund balance is 8900. `shortfall` against the fair NAV of 9000 is 100.

The control subtracts only 1000 from NAV and transfers only 1000. The fee receiver stays at 0 and the fund holds 9000.

## Diagrams

```mermaid
flowchart TD
    A["NAV starts at 10000"] --> B["Gross withdrawal is 1000 and the fee inside it is 100"]
    B --> C["VULN: nav drops by 1000 plus 100"]
    C --> D["User is paid 1000 and the fee receiver is paid 100"]
    D --> E["NAV and assets are both 8900"]
    E --> F["Fair NAV is 9000, so the vault is short 100"]
    F --> G["Control subtracts 1000 only and keeps the 100"]
```

## Impact

One 1000 withdrawal removes 1100 from the fund. The vault is short 100 relative to the assets that should have remained. Every later withdrawal widens the same hole by its fee.

## Fix

**Lower NAV by the gross withdrawal only, not by the fee inside it.** `_updateVaultState` now
does `nav = nav - withdrawAmount`, and `withdraw()` no longer transfers the management fee out on
top of the gross. `navDrop` records the same single drop. The storage layout and the interface are
unchanged; the unused `feeAmount` parameter is kept so the call site stays as it was. This is the
change Harmonix shipped: the published
[fundContract.sol](https://github.com/harmonixfi/core-smart-contract/blob/81e5710b0d0402e8e3f4c95de0626e162f3af34f/contracts/vaults/hyperliquid/fundContract.sol#L878-L889)
subtracts only `withdrawAmount` from NAV.

```diff
         lastFee = managementFee;
         _updateVaultState(withdrawAmount, managementFee);
         token.transfer(msg.sender, withdrawAmount);
-        token.transfer(feeReceiver, managementFee);
+        // FIX: the fee is inside withdrawAmount, so it is not transferred out a second time
     }
 
     // fundContract.sol _updateVaultState
     function _updateVaultState(uint256 withdrawAmount, uint256 feeAmount) internal {
         withdrawPoolAmount = withdrawAmount;
-        // @> VULN: nav drops by withdrawAmount + feeAmount even though the fee is already inside withdrawAmount
-        nav = nav - (withdrawAmount + feeAmount);
+        // FIX: the fee is already inside withdrawAmount, so NAV drops by withdrawAmount only
+        nav = nav - withdrawAmount;
         // FIX: nav = nav - withdrawAmount
-        navDrop = withdrawAmount + feeAmount;
+        navDrop = withdrawAmount;
     }
```

**Why it stops the exploit.** The harm is the second removal of the 100 fee: NAV and assets fall
by 1100 for a 1000 withdrawal. With the fix NAV goes from 10000 to 9000, the user is paid the
gross 1000 once, and the fund still holds 9000. The run's check that the drop is 1100 reverts
with `drop is not 1100`, the whole run is rolled back, and the fee receiver holds 0. Repeating
the same steps outside the run, NAV and the asset balance both end at 9000.

**Provenance.** Shieldify marks H-04 as Fixed (fix review commit `9fd411cb` in the private
`harmonixfi/core-contracts` repo). The `fundContract.sol` Harmonix later published in
`harmonixfi/core-smart-contract` has `_updateVaultState(vaultState, withdrawAmount)` doing
`nav -= withdrawAmount`, with the fee term and the fee parameter gone, and its `_withdraw` sends no
per-withdrawal management fee (the fee is minted as shares in `harvestManagementFee`). The patch
makes the same change in the PoC's model: it drops the fee term from the NAV subtraction and
removes the fee transfer that the model adds on top of the gross.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57889-h-04-faulty-nav-update-logic-creates-compounding-asset-deple.sol](patch/src/test/57889-h-04-faulty-nav-update-logic-creates-compounding-asset-deple.sol);
[test/57889-h-04-faulty-nav-update-logic-creates-compounding-asset-deple_patch.sol](test/57889-h-04-faulty-nav-update-logic-creates-compounding-asset-deple_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_navAndAssetsDropBy1100` (control, original code) | PASS: NAV and assets 8900, fair NAV 9000, short 100, fee receiver paid 100 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `drop is not 1100`; fee receiver 0; same steps leave NAV 9000 and assets 9000 |
| `test_patched_repeatedWithdrawalsKeepNavEqualToAssets` (functionality) | PASS: five 1000 withdrawals leave NAV and assets at 5000, users receive 5000, a full exit empties both to 0 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed fund. "Go to the fix" stops on the NAV update that now subtracts the
gross only.

## How to reproduce

```bash
cd 57889-h-04-faulty-nav-update-logic-creates-compounding-asset-deple_exp
forge test -vv
```

`run()` does not warp. The control test leaves 9000 in the vault and 0 on the fee receiver.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/57889-h-04-faulty-nav-update-logic-creates-compounding-asset-deple.md
- Shieldify report: https://github.com/shieldify-security/audits-portfolio-md/blob/main/HarmonixFinance-Hyperliquid-Security-Review.md
- Reviewed tree: https://github.com/harmonixfi/core-contracts/blob/f02157aba919dcdd4a1133669361224108c5caef/contracts/vaults/hyperliquid/fundContract.sol

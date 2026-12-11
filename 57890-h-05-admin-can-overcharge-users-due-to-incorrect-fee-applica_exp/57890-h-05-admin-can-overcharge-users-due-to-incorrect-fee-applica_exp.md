# Harmonix — a withdrawal is charged 100 instead of the 3.5 trading fee

> **Vulnerability classes:** vuln/logic/fee-calculation

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57890-h-05-admin-can-overcharge-users-due-to-incorrect-fee-applica_exp.sol](test/57890-h-05-admin-can-overcharge-users-due-to-incorrect-fee-applica_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57890-h-05-admin-can-overcharge-users-due-to-incorrect-fee-applica.md -->
<!-- date: 2025-04 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — charged **100**, fair trading fee **3.5**, overcharge **96.5** |
| **Protocol** | Harmonix `FundContract` |
| **Vulnerable code** | `(_shares * userWithdraw.managementFee) / userWithdraw.shares` |
| **Bug class** | The trading-fee line reads the management fee |
| **Finding** | Shieldify — Harmonix Hyperliquid, April 2025 · H-05 · id 57890 |
| **Report** | [HarmonixFinance-Hyperliquid-Security-Review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/HarmonixFinance-Hyperliquid-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57890-h-05-admin-can-overcharge-users-due-to-incorrect-fee-applica.md) |
| **Status** | The rates are the published 1% and 0.035%. No admin sets a higher fee. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`initiateWithdrawal` stores the management fee, which is **1%** of the shares. It does not store the trading fee, which is **0.035%**. `_withdraw` then computes `sharesTradingFee` from `userWithdraw.managementFee`.

On a **10,000** share withdrawal the fee receiver is paid **100**. The fair trading fee is **3.5**. The user is short **96.5**. About 28.6 times, the report's "nearly 30 times".

The rates are constants. The attack does not call an admin setter.

## The vulnerable code

```solidity
function _sharesTradingFee(WithdrawData memory userWithdraw, uint256 _shares) internal view returns (uint256) {
    // @> VULN: trading fee is computed from managementFee, which is 1% of shares, not 0.035%
    return (_shares * userWithdraw.managementFee) / userWithdraw.shares;
}
```

That return is the line the report quotes.

## Root cause

When `_shares` equals `userWithdraw.shares`, the expression equals `managementFee`. The management fee was computed as `shares * 10_000 / 1_000_000`. The trading fee is `shares * 350 / 1_000_000`. The withdrawal uses the first number under the second name.

## Preconditions

- Management fee is 1%. Trading fee is 0.035%. Both are the published rates.
- The user withdraws the full 10,000 shares they queued.
- Share price is 1, so the gross is 10,000 assets.

## Attack walkthrough

1. `initiateWithdrawal(10_000)` stores `managementFee = 100`.
2. The fund is minted 10,000 USDC.
3. `withdraw` loads that struct and returns 100 as the trading fee.
4. The fee receiver is transferred 100. The user receives 9,900.
5. Fair is 3.5. Overcharge is 96.5.

Control: `_sharesTradingFee` returns `fairTradingFee`. The receiver gets 3.5 and the user gets 9,996.5.

## Diagrams

```mermaid
flowchart TD
  A["Queue 10000 shares"] --> B["Store management fee of 100"]
  B --> C["Trading fee was never stored"]
  C --> D["Withdraw scales by managementFee"]
  D --> E["Fee receiver is paid 100"]
  E --> F["Fair charge is 3.5 so the user loses 96.5"]
```

## Impact

The withdrawer pays **96.5** more than the trading fee on this 10,000 withdrawal. Every full withdrawal is charged at the management-fee rate instead of the trading-fee rate.

## Remediation

Store the trading fee at initiation and use that stored value in `_sharesTradingFee`.

## Fix

**Store the trading fee at initiation and charge it instead of the management fee.**
`WithdrawData` gains one field, `tradingFee`, appended after the existing ones.
`initiateWithdrawal` fills it with `_shares * TRADING_PPM / PPM`, and `_sharesTradingFee` scales
`tradingFee` instead of `managementFee`. The management fee is still computed and stored as
before; the rates, the other state variables and the external functions are unchanged (the
`userWithdrawOf` getter returns one more value). The PoC-only view `chargedTradingFee`, which
repeated the buggy expression, now returns `_sharesTradingFee`, so it reports what `_withdraw`
actually charges.

```diff
     struct WithdrawData {
         uint256 shares;
         uint256 managementFee;
         uint256 withdrawAmount;
+        uint256 tradingFee; // FIX: the trading fee is stored at initiation too
     }
@@
     function initiateWithdrawal(uint256 _shares) external virtual {
         uint256 withdrawAmount = _shares;
         uint256 managementFee = _shares * MANAGEMENT_PPM / PPM;
+        uint256 tradingFee = _shares * TRADING_PPM / PPM; // FIX: 0.035% of the shares
         sharesOf[msg.sender] = _shares;
         userWithdrawOf[msg.sender] = WithdrawData({
             shares: _shares,
             managementFee: managementFee,
-            withdrawAmount: withdrawAmount
+            withdrawAmount: withdrawAmount,
+            tradingFee: tradingFee
         });
     }
 
     function _sharesTradingFee(WithdrawData memory userWithdraw, uint256 _shares) internal view virtual returns (uint256) {
-        // @> VULN: trading fee is computed from managementFee, which is 1% of shares, not 0.035%
-        return (_shares * userWithdraw.managementFee) / userWithdraw.shares;
+        // FIX: scale the stored trading fee (0.035%), not the management fee (1%)
+        return (_shares * userWithdraw.tradingFee) / userWithdraw.shares;
     }
@@
     function chargedTradingFee(address user, uint256 shares) external view returns (uint256) {
         WithdrawData memory userWithdraw = userWithdrawOf[user];
-        return (shares * userWithdraw.managementFee) / userWithdraw.shares;
+        return _sharesTradingFee(userWithdraw, shares); // FIX: report what _withdraw charges
     }
```

**Why it stops the exploit.** The overcharge comes from the fee line scaling the stored 1%
management fee (100 on 10,000 shares). With the fix it scales the stored 0.035% trading fee:
`(10,000 * 3.5) / 10,000 = 3.5`. The same run's withdrawal pays 3.5 to the fee receiver, and the
run's check that 100 was charged (`require(charged == CHARGED)`) reverts with `charged 100`, so the
whole run is rolled back and the fee receiver holds 0. Replaying the same steps outside the
`Exploit` and letting them commit, the receiver gets 3.5 and the user 9,996.5: the 96.5 stays with
the user.

**Provenance.** Shieldify's recommendation for H-05: store the trading fee in `WithdrawData`
during `initiateWithdrawal` and use it instead of the management fee in `_withdraw`. The report
marks the finding Fixed and names fix-review commit `9fd411cb` of `harmonixfi/core-contracts`, but
that repository is not public, so the shipped code could not be read. The patch implements the
recommendation as written, with the partial-withdrawal pro-rata scaling of the original line kept.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57890-h-05-admin-can-overcharge-users-due-to-incorrect-fee-applica.sol](patch/src/test/57890-h-05-admin-can-overcharge-users-due-to-incorrect-fee-applica.sol);
[test/57890-h-05-admin-can-overcharge-users-due-to-incorrect-fee-applica_patch.sol](test/57890-h-05-admin-can-overcharge-users-due-to-incorrect-fee-applica_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_withdrawal_charges_the_management_fee` (control, original code) | PASS: charged 100, fair 3.5, fee receiver 100, user 9,900 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `charged 100`, fee receiver 0; the same steps committed pay 3.5 to the receiver and 9,996.5 to the user |
| `test_patched_tradingFeeChargedProRata` (functionality) | PASS: both fees stored (100 and 3.5); 4,000 of 10,000 shares pays 1.4, user gets 3,998.6; a second user's 2,000 shares pays 0.7 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed `FundContract`. "Go to the fix" stops on the fee line inside the
withdrawal, which now returns 3.5.

## Sources

- [AuditVault finding 57890](https://github.com/Auditware/AuditVault/blob/main/findings/57890-h-05-admin-can-overcharge-users-due-to-incorrect-fee-applica.md)
- [Shieldify Harmonix Hyperliquid review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/HarmonixFinance-Hyperliquid-Security-Review.md)
- [fundContract.sol at f02157ab](https://github.com/harmonixfi/core-contracts/blob/f02157aba919dcdd4a1133669361224108c5caef/contracts/vaults/hyperliquid/fundContract.sol)

### Taxonomy

- `vuln/logic/fee-calculation` · `vuln/logic/incorrect-calculation`

# EVAA — a short liquidation fee locks the user vault

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/liquidation-logic

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62252-insufficient-fee-validation-leading-to-user-contract-state-l.md -->
<!-- date: 2025-08 -->

## Key info

| | |
|---|---|
| **Protocol** | EVAA Finance |
| **Finding** | Trail of Bits, AuditVault 62252 |
| **Vulnerable code** | master liquidate fee check |
| **Harm** | 0.51 ether sets state to 1. Withdraw reverts. 100e18 stays in the user vault. |
| **Chain** | local synthetic |

## TL;DR

The FunC check accepts `msg_value` when it covers `enough_fee` and does not add `TON_reserve_amount`. Those numbers in the report are 0.02 TON and 0.50 TON, so the call needs 0.52. A liquidate with 0.51 passes, the user contract increments `state`, and the completion message is never applied. The later withdraw sees `state != 0` and reverts. 100e18 stays in the vault. The control rejects 0.51, leaves state at 0, and the withdraw pays 100e18.

## The vulnerable code

```solidity
if (msg.value < ENOUGH_FEE) {
    payable(msg.sender).transfer(msg.value);
    return;
}
// @> VULN: 0.51 ether cleared enough_fee and never reserved 0.50 on top
user.lockForLiquidation();
if (msg.value < ENOUGH_FEE + TON_RESERVE) {
    return;
}
```

The fix requires `msg.value >= enough_fee + TON_reserve` before the state increment.

## Root cause

The user contract treats `state != 0` as a lock. The master increments state before it knows the message can pay the reserve and finish. A value in the window locks the account with no completion.

## Preconditions

`enough_fee` is 0.02 ether. `TON_reserve` is 0.50 ether. The call sends 0.51 ether. The user vault holds 100e18. One block. No warp.

## Attack walkthrough

1. 100e18 is minted into the user vault.
2. `liquidate` is called with 0.51 ether.
3. 0.51 is not below 0.02, so the refund branch is skipped.
4. `state` becomes 1. 0.51 is below 0.52, so completion is skipped.
5. `withdraw(100e18)` reverts. The vault still holds 100e18. The owner receives 0.

## Diagrams

```mermaid
flowchart TD
    A["User vault holds 100e18 and state is 0"] --> B["liquidate is called with 0.51 ether"]
    B --> C["VULN: check is only enough_fee of 0.02"]
    C --> D["state becomes 1 and completion is skipped"]
    D --> E["withdraw reverts and 100e18 stays in the vault"]
```

## Impact

The depositor cannot withdraw. 100e18 remains in the user vault. The control reverts the 0.51 ether liquidate, state stays 0, and withdraw pays 100e18 to the owner.

## Remediation

Require `msg.value >= enough_fee + TON_reserve_amount` before incrementing the user state.

## Fix

**Count the TON reserve in the liquidation fee check.** `liquidate()` now refunds unless `msg.value` covers `ENOUGH_FEE + TON_RESERVE` (0.52 ether), before it calls `lockForLiquidation()`. The refund branch, `UserVault`, the storage layout and the interface are unchanged. This is the fix EVAA shipped for TOB-EVAA-7 (commit `c15b380`, recorded in the [Trail of Bits fix review](https://github.com/trailofbits/publications/blob/master/reviews/2025-08-evaafinance-securityreview.pdf)).

```diff
     function liquidate() external payable {
-        if (msg.value < ENOUGH_FEE) {
+        if (msg.value < ENOUGH_FEE + TON_RESERVE) {
             payable(msg.sender).transfer(msg.value);
             return;
         }
-        // @> VULN: 0.51 ether cleared enough_fee and never reserved 0.50 on top
+        // FIX: the check above counts TON_reserve, so state only moves when completion is paid for
         user.lockForLiquidation();
         if (msg.value < ENOUGH_FEE + TON_RESERVE) {
             return;
```

**Why it stops the exploit.** The attack needs a value that clears the fee check but cannot pay for completion. With the reserve in the check there is no such value: 0.51 ether is below 0.52 ether, so `liquidate()` takes the refund branch and `state` stays 0. In this model the refund goes to the exploit contract, which has no `receive`, so the transfer reverts and the whole `run()` unwinds. The owner can still withdraw the 100e18. A liquidation that pays 0.52 ether still locks and completes (`state` goes 0 → 1 → 0).

**Provenance.** Trail of Bits recommended adding the TON reserve amount to the fee validation. The report's fix review marks the finding Resolved in commit `c15b380` of the private `evaafi/contracts_internal` repository: the checked `msg_value` is reduced by `liquidate_incoming_amount`, the same amount `liquidate_ton` reserves. The public `evaafi/contracts` v8 `master-liquidate.fc` has that shape (`liquidate_ton` passes `msg_value - liquidate_incoming_amount` into the `msg_value < enough_fee` check). The patch writes the same condition as `msg.value < ENOUGH_FEE + TON_RESERVE`, which avoids the Solidity underflow a subtraction would hit below 0.5 ether. The later `msg.value < ENOUGH_FEE + TON_RESERVE` early return is now unreachable; it is left in place so line numbers stay stable.

**Verified with Foundry.** Patched source: [patch/src/test/62252-insufficient-fee-validation-leading-to-user-contract-state-l.sol](patch/src/test/62252-insufficient-fee-validation-leading-to-user-contract-state-l.sol). Tests: [test/62252-insufficient-fee-validation-leading-to-user-contract-state-l_patch.sol](test/62252-insufficient-fee-validation-leading-to-user-contract-state-l_patch.sol).

```bash
cd 62252-insufficient-fee-validation-leading-to-user-contract-state-l_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_short_fee_locks_withdraw` (control, original code) | PASS: state 1, withdraw reverts, 100e18 stuck |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts, state 0, the owner withdraws 100e18 |
| `test_patched_shortFeeRefundedUserStaysFree` (functionality) | PASS: a 0.51 ether liquidator gets the 0.51 back, state 0, withdraw pays |
| `test_patched_fullFeeLiquidationCompletes` (functionality) | PASS: 0.52 ether locks and completes, state back to 0, withdraw pays |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" shows the fee check in `liquidate()` sending the 0.51 ether back before the user vault is locked.

## How to reproduce

```bash
cd 62252-insufficient-fee-validation-leading-to-user-contract-state-l_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/62252-insufficient-fee-validation-leading-to-user-contract-state-l.md
- Trail of Bits report: https://github.com/trailofbits/publications/blob/master/reviews/2025-08-evaafinance-securityreview.pdf
- Quoted FunC: `master-liquidate.fc` fee check and `user-liquidate.fc` `state + 1`, plus the withdraw guard in `user-supply-withdrawal.fc`. This synthetic is the same check in Solidity. The audited contracts are FunC.

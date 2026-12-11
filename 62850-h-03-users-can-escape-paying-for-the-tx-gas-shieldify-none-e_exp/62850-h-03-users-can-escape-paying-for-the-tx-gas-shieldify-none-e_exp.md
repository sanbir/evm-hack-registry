# Etherspot — a gas-tank user withdraws the balance that should repay sponsored gas

> **Vulnerability classes:** `vuln/logic/missing-check` · `vuln/logic/fee-calculation`

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e_exp.sol](test/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e.md -->
<!-- date: 2025-09 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the user pulls back **1,000 GAS** after a **1,000 GAS** sponsorship; the fee receiver is paid **0** |
| **Protocol** | Etherspot `GasTankPaymaster.gasTankWithdraw` |
| **Vulnerable code** | `token.transfer` of the full balance with no read of the unpaid sponsorship |
| **Bug class** | Sponsored gas is recorded after the fact and can be withdrawn first |
| **Finding** | Shieldify H-03 — Etherspot GasTank paymaster · id 62850 |
| **Report** | [Shieldify review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-GasTankPaymasterModule-Extended-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e.md) |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

The paymaster checks that a user will pay, executes the sponsored operation, and only then asks an admin to call `repaySponsoredTransaction`. `_postOp` adds to `sponsored` and does not escrow tokens. `gasTankWithdraw` transfers `balances[user]` with no look at that debt.

The user has 1,000 GAS on deposit. A sponsorship of 1,000 GAS is recorded. The user withdraws 1,000. The owner's repay reverts with insufficient balance. The fee receiver stays at 0, and `sponsored` is still 1,000.

The fixed tank sets `isWithdrawPaused` in `postOp`. The withdraw reverts, and the repay credits the fee receiver with 1,000.

## The vulnerable code

```solidity
function gasTankWithdraw(uint256 amount) external {
    uint256 currentBalance = balances[msg.sender];
    if (currentBalance < amount) revert("GasTankPaymaster_InsufficientBalance");
    token.transfer(msg.sender, amount); // @> VULN: unpaid sponsored gas is ignored
    balances[msg.sender] = currentBalance - amount;
}
```

```diff
 function gasTankWithdraw(uint256 amount) external {
+    require(!isWithdrawPaused[msg.sender], "withdraw paused");
     uint256 currentBalance = balances[msg.sender];
```

`postOp` sets the pause. `repaySponsoredTransaction` clears it once `sponsored` is zero.

## Attack walkthrough

1. The tank already holds the user's 1,000 GAS deposit. The user's wallet is empty.
2. `postOp` records a 1,000 GAS sponsorship. The token balance is not reduced.
3. `gasTankWithdraw(1000)` transfers the tokens back. There is no pause and no debt check.
4. `repaySponsoredTransaction` reverts. The fee receiver's internal balance stays 0. The debt is still 1,000.

## Diagrams

```mermaid
flowchart TD
  A["User has 1000 GAS deposited"] --> B["postOp records a 1000 sponsorship and escrows nothing"]
  B --> C["User calls gasTankWithdraw for 1000"]
  C --> D["Tokens return to the user"]
  D --> E["Owner repay reverts and the fee receiver gets 0"]
```

## Impact

The paymaster has already paid for the user operation. The user leaves with the entire deposit, so the fee receiver cannot be repaid. In this run the sponsored fee equals the deposit, so the escaped amount is 1,000 GAS.

## Fix

**Reserve unpaid sponsored gas and let users withdraw only the rest.** `gasTankWithdraw()` now
subtracts the user's unpaid sponsorship from the balance before the check, so only the unreserved
part can leave the tank. The PoC's tank already tracks that debt in `sponsored` (`postOp` adds
to it, `repaySponsoredTransaction` subtracts from it), so the patch reuses it as the reserve.
Nothing else changes: storage layout, interface, `postOp` and the repay are untouched. This is
the mechanism Etherspot shipped (`reservedForRepayment`, [commit c82e4a1](https://github.com/etherspot/etherspot-modular-accounts/commit/c82e4a1a6ae093492ffc96793a0b06040f2480a5)).

```diff
     function gasTankWithdraw(uint256 amount) external {
         uint256 currentBalance = balances[msg.sender];
-        if (currentBalance < amount) revert("GasTankPaymaster_InsufficientBalance");
-        token.transfer(msg.sender, amount); // @> VULN: withdraw does not check the unpaid sponsored gas
+        uint256 reserved = sponsored[msg.sender]; // FIX: unpaid sponsored gas is reserved for repayment
+        uint256 availableBalance = currentBalance > reserved ? currentBalance - reserved : 0;
+        if (availableBalance < amount) revert("GasTankPaymaster_InsufficientBalance"); // FIX: only the unreserved part
+        token.transfer(msg.sender, amount);
         balances[msg.sender] = currentBalance - amount;
     }
```

**Why it stops the exploit.** The attack needs `gasTankWithdraw(1000)` to succeed after `postOp`
recorded a 1,000 GAS sponsorship. With the fix the available balance is 1,000 - 1,000 = 0, so the
withdraw reverts with `GasTankPaymaster_InsufficientBalance` before any token moves. The revert
unwinds `run()`: the tank keeps the 1,000 GAS and the user's wallet stays at 0. Run step by step,
the owner's `repaySponsoredTransaction` then credits the fee receiver with the full 1,000 GAS.
Users with no unpaid sponsorship can still withdraw everything.

**Provenance.** Shieldify recommended an `isWithdrawPaused` flag set in `_postOp`, cleared by the
repay and checked in `gasTankWithdraw`; the PoC's `GasTankFixed` and the TL;DR above model that
recommendation. Etherspot's fix, in commit c82e4a1 ("Audit Fixes", part of the fixes-review
commit [4d4babe](https://github.com/etherspot/etherspot-modular-accounts/tree/4d4babe5ae1db9f690ade6f8f68ca4c5f4089ffb)
named in the report), is a reservation instead: `_postOp` adds the token cost to
`reservedForRepayment`, `gasTankWithdraw` only releases `balance - reserved`, and
`repaySponsoredTransaction` lowers the reserve. The patch applies that withdraw check. Its
saturating reserve decrease when the owner repays more than is reserved is left out, since it is
not part of this bug.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e.sol](patch/src/test/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e.sol);
[test/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e_patch.sol](test/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_withdraw_escapes_the_sponsored_gas` (control, original code) | PASS: the user withdraws 1,000 GAS, the fee receiver gets 0, the 1,000 sponsorship stays unpaid |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `GasTankPaymaster_InsufficientBalance`; the tank keeps 1,000 GAS, the user's wallet holds 0 |
| `test_patched_sponsoredGasIsRepaid` (attack steps, withdraw caught) | PASS: withdrawing 1,000 (or even 1 wei) reverts; the owner's repay credits the fee receiver with 1,000 and clears the debt |
| `test_patched_withdrawUnreservedBalance` (functionality) | PASS: 400 withdrawn with no debt; with 250 owed, 351 reverts and 350 succeeds; after the repay a 100 deposit can be withdrawn in full |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed tank. "Go to the fix" stops on the check in `gasTankWithdraw` that
finds an available balance of 0 and reverts.

## Sources

- [AuditVault 62850](https://github.com/Auditware/AuditVault/blob/main/findings/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e.md)
- [Shieldify Etherspot GasTank review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-GasTankPaymasterModule-Extended-Security-Review.md)
- [etherspot-modular-accounts audit branch](https://github.com/etherspot/etherspot-modular-accounts/blob/audit/GTP-CAM-RLV-IM/src/paymaster/GasTankPaymaster.sol) — `gasTankWithdraw` and `repaySponsoredTransaction`

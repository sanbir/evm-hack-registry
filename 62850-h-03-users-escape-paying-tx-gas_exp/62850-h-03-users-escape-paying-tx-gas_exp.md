# Etherspot GasTankPaymaster — user withdraws before sponsored gas repayment

> **Vulnerability classes:** vuln/logic/state-update · vuln/dos/frozen-funds
>
> **Reproduction:** local synthetic Foundry reduction; the complete passing trace is in [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e.md -->
<!-- date: 2025-01 -->

## Key info

| Field | Value |
|---|---|
| Loss | The user withdraws 100 units while 80 units of sponsored gas remain unpaid. |
| Vulnerable contract | `GasTank.withdraw` in [test/62850-h-03-users-escape-paying-tx-gas.sol](test/62850-h-03-users-escape-paying-tx-gas.sol) |
| Attacker EOA | `0x1111111111111111111111111111111111111111` |
| Attack contract | `Exploit` |
| Attack tx | Local Foundry `Exploit.run()` |
| Chain · block · date | Ethereum model · block 0 · synthetic |
| Compiler | Solidity `^0.8.24` |
| Bug class | Withdrawal does not account for outstanding sponsored gas |

## TL;DR

`postOp` records a user's gas debt, but `withdraw` remains unrestricted. The user can empty the GasTank before the asynchronous repayment job runs, leaving the paymaster unable to collect fees.

## Background

The audited design settles paymaster gas after execution from an emitted event. Until repayment, the user's balance must be reserved or withdrawals paused.

## The vulnerable code

```solidity
function withdraw(uint256 amount) external {
    require(balances[msg.sender] >= amount, "insufficient");
    // @> VULN: withdrawal ignores unpaid sponsored transactions.
    balances[msg.sender] -= amount;
}
```

## Root cause

The balance used for withdrawal is not reduced or locked when `postOp` records gas. A later withdrawal can race the administrative repayment.

## Preconditions

- The user has a funded GasTank balance.
- A sponsored operation has completed and produced an unpaid gas amount.
- Repayment is asynchronous and withdrawal has no pending-debt check.

## Attack walkthrough

1. The user deposits 100 units and `postOp` records 80 units owed.
2. The same user calls `withdraw(100)` before repayment.
3. Balance reaches zero while `unpaid` remains 80; the passing assertion is at [output.txt:4](output.txt#L4).

## Diagrams

```mermaid
flowchart LR
    P[Paymaster postOp: unpaid = 80] --> W[User withdraws 100]
    W --> Z[GasTank balance = 0]
    Z --> F[Repayment cannot collect fee]
```

## Remediation

Track a reserved/pending amount per user, block or cap withdrawals while it is nonzero, and clear the reservation atomically only when repayment succeeds. For cross-chain settlement, reserve before execution.

## Fix

**Keep unpaid sponsored gas reserved in the GasTank balance.** `withdraw` now lets a user take
only the part of the balance not owed for sponsored operations, `balances - unpaid` (0 when the
debt exceeds the balance). Nothing else changes: same storage layout, same functions, same
revert string. This is the fix Etherspot shipped in the fixes-review commit
([`GasTankPaymaster.sol` at 4d4babe](https://github.com/etherspot/etherspot-modular-accounts/blob/4d4babe5ae1db9f690ade6f8f68ca4c5f4089ffb/src/paymaster/GasTankPaymaster.sol)),
applied to the PoC's model.

```diff
     function withdraw(uint256 amount) external {
-        require(balances[msg.sender] >= amount, "insufficient");
-        // @> VULN: withdrawal ignores unpaid sponsored transactions.
+        uint256 available = balances[msg.sender] > unpaid[msg.sender] ? balances[msg.sender] - unpaid[msg.sender] : 0;
+        require(available >= amount, "insufficient"); // FIX: unpaid sponsored gas stays reserved
         balances[msg.sender] -= amount;
     }
```

**Why it stops the exploit.** The attack is a withdrawal of the full 100 units after `postOp`
has recorded 80 units of gas owed and before the repayment runs. With the fix only
100 - 80 = 20 units are free, so `withdraw(100)` reverts with `insufficient` and the run is
rolled back: the tank keeps the user's 100 units, enough to collect the 80 owed. The user can
still withdraw the free 20, and everything once nothing is owed.

**Provenance.** Shieldify recommended a per-user `isWithdrawPaused` flag set in `_postOp` and
cleared in `repaySponsoredTransaction`. Etherspot implemented a finer version: a
`reservedForRepayment` mapping that `_postOp` increases by the actual token cost,
`gasTankWithdraw` subtracts from the balance before its check, and `repaySponsoredTransaction`
reduces. The PoC's `GasTank` already records the owed amount in `unpaid`, so the patch adds the
withdrawal check against it. The model has no repayment function, so there is no reservation to
release.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62850-h-03-users-escape-paying-tx-gas.sol](patch/src/test/62850-h-03-users-escape-paying-tx-gas.sol);
[test/62850-h-03-users-escape-paying-tx-gas_patch.sol](test/62850-h-03-users-escape-paying-tx-gas_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_user_withdraws_before_async_gas_repayment` (control, original code) | PASS: balance 100 to 0 while `unpaid` stays 80 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `insufficient`; replayed step by step, the balance stays 100 against 80 owed |
| `test_patched_withdrawUnreservedBalance` (withdrawals still work) | PASS: full withdrawal with no debt; with 80 owed, 20 withdrawable and then 1 more rejected; a 50 top-up withdrawable; debt above balance allows nothing |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `GasTank`. "Go to the fix" stops on the `withdraw(100)` call that
now reverts.

## How to reproduce

```bash
cd evm-hack-registry/62850-h-03-users-escape-paying-tx-gas_exp
forge test -vvvvv
```

## Sources

- [AuditVault finding #62850](https://github.com/Auditware/AuditVault/blob/main/findings/62850-h-03-users-can-escape-paying-for-the-tx-gas-shieldify-none-e.md)
- [Shieldify Etherspot GasTank review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-GasTankPaymasterModule-Extended-Security-Review.md)
- [Synthetic test](test/62850-h-03-users-escape-paying-tx-gas.sol)

*Reference: https://github.com/shieldify-security/audits-portfolio-md/blob/main/Etherspot-GasTankPaymasterModule-Extended-Security-Review.md*

# Radius EVMAuth — a burn debits the zero address and leaves the holder unchanged

> **Vulnerability classes:** vuln/logic/wrong-condition · vuln/logic/state-update

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/62865-incorrect-account-assignment-in-token-burning-logic-trailofb_exp.sol](test/62865-incorrect-account-assignment-in-token-burning-logic-trailofb_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62865-incorrect-account-assignment-in-token-burning-logic-trailofb.md -->
<!-- date: 2025-10 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a burn of **100 AUTH** reverts, and the holder still has **100 AUTH** |
| **Protocol** | Radius Technology EVMAuth |
| **Vulnerable code** | `_update` sets `address _account = to` on the burn path, and `to` is `address(0)` |
| **Bug class** | Burn debits the wrong account, so the holder's balance is not reduced |
| **Finding** | Trail of Bits — Radius Technology EVMAuth, October 2025 · id 62865 |
| **Report** | [EVMAuth security review](https://github.com/trailofbits/publications/blob/master/reviews/2025-10-radiustechnology-evmauth-securityreview.pdf) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/62865-incorrect-account-assignment-in-token-burning-logic-trailofb.md) |
| **Status** | Reproduced here as a local synthetic. |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

The burn arm of `_update` does `address _account = to`. For a burn, `to` is `address(0)`, so the debit targets the zero address. That account has no tokens, the debit reverts, and the holder's balance is unchanged.

With **N = 100 AUTH**:

- The burn call reverts inside `_burnGroupBalances`.
- The holder still has **100 AUTH**. `burned` stays **0**.
- Control assigns `_account = from` (the caller) and the same burn leaves the holder at **0** and records **100 AUTH** burned.

## The vulnerable code

```solidity
// Burning
else if (to == address(0)) {
    address _account = to; // @> VULN: should be `from`
    _burnGroupBalances(_account, _id, _amount);
    _pruneGroups(_account, _id);
}
```

`_burnGroupBalances` requires `balanceOf(account) >= amount` and then subtracts. The zero address fails that require. The holder's slot is never written.

The fix is `address _account = from`.

## Root cause

The burn account is taken from the transfer's `to` parameter. On a burn that parameter is the zero address by convention, not the token holder. The subsequent group burn and prune therefore never touch the holder, and the revert rolls back the whole debit.

## Preconditions

- The holder has **100 AUTH**.
- A caller burns them by calling `update(holder, address(0), 100 AUTH)`.

## Attack walkthrough

1. Mint 100 AUTH to the holder.
2. Call `update` with `to = address(0)`. The burn branch assigns `_account = to`.
3. `_burnGroupBalances` reads `balanceOf(address(0))`, which is 0, and reverts.
4. The outer call catches that revert. The holder balance is still 100 AUTH. `burned` is 0.

Control: the same mint and burn, with `_account = from`. The caller's balance becomes 0 and `burned` is 100 AUTH.

## Diagrams

```mermaid
flowchart TD
  A["Holder has 100 AUTH"] --> B["Burn sets the account to the zero address"]
  B --> C["Debit of the zero address reverts"]
  C --> D["Holder still has 100 AUTH and burned is 0"]
  D --> E["Burning the caller instead leaves the holder at 0"]
```

## Impact

The holder keeps **100 AUTH** after a burn that was supposed to revoke them. The recorded burn amount is **0**. Access that keys off this balance continues. Burning the caller, which is the intended account, removes the full **100 AUTH**.

## Remediation

Set the burn account to `from`, the holder whose tokens are being destroyed, and keep the balance check on that account.

## Fix

**Debit the holder in from, not the zero address, on a burn.** The burn arm of `update` sets
`debitAccount = from` instead of `to`, so `_burnGroupBalances` and `_pruneGroups` act on the holder
whose tokens are being destroyed. That is the only code change: the storage layout (including
`debitAccount`), the interface and the mint and transfer arms are as before. This is the change
EVMAuth shipped after the review: the burn branch of the rewritten
[`TokenEphemeral._updateBalanceRecords`](https://github.com/evmauth/evmauth-core/blob/54a99e37f154844c6c4140f3ad1ed4ad14d7b474/src/base/TokenEphemeral.sol)
deducts from and prunes `from`.

```diff
         } else if (to == address(0)) {
             // Burning
-            // @> VULN: the burn account is `to` (address(0)), not the holder in `from`
-            debitAccount = to;
+            // FIX: the burn account is the holder in `from`, not `to` (address(0))
+            debitAccount = from;
             _burnGroupBalances(debitAccount, amount);
             _pruneGroups(debitAccount);
         } else {
```

**Why it stops the exploit.** The harm is a burn that cannot revoke: `update(holder, address(0), 100 AUTH)`
debited the zero address, reverted with `short`, and the holder kept **100 AUTH**. With the fix the
same call debits the holder, the balance check passes, the holder drops to **0** and `burned` becomes
**100 AUTH**. The run's check that the burn failed (`require(burnSucceeded == false, "burn reverted")`)
then reverts with `burn reverted`, and the bug's outcome (holder still at 100 AUTH, 0 burned) never appears.

**Provenance.** Trail of Bits' short-term recommendation is to correct the account assignment in
the burn branch of `_update`. The report's fix-review target, evmauth-core commit
[54a99e3](https://github.com/evmauth/evmauth-core/tree/54a99e37f154844c6c4140f3ad1ed4ad14d7b474),
restructured the contracts; its burn branch calls `_deductFromBalanceRecords(from, …)` and
`pruneBalanceRecords(from, …)`. The patch applies that substitution, `from` for `to`, to this
PoC's one-line account assignment.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62865-incorrect-account-assignment-in-token-burning-logic-trailofb.sol](patch/src/test/62865-incorrect-account-assignment-in-token-burning-logic-trailofb.sol);
[test/62865-incorrect-account-assignment-in-token-burning-logic-trailofb_patch.sol](test/62865-incorrect-account-assignment-in-token-burning-logic-trailofb_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_burn_does_not_reduce_the_holder` (control, original code) | PASS: burn reverts, holder keeps 100 AUTH, `burned` is 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `burn reverted`; the same mint and burn then leave the holder at 0 with 100 AUTH burned |
| `test_patched_mintTransferBurnStillWork` (functionality) | PASS: mint 100, transfer 30, burn 20 leaves 50/30 and 20 burned; a 31 AUTH burn of a 30 AUTH holder still reverts with `short` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed token. "Go to the fix" stops on the burn's account assignment, which now
takes `from`.

## Sources

- [AuditVault finding 62865](https://github.com/Auditware/AuditVault/blob/main/findings/62865-incorrect-account-assignment-in-token-burning-logic-trailofb.md)
- [Trail of Bits EVMAuth review, October 2025](https://github.com/trailofbits/publications/blob/master/reviews/2025-10-radiustechnology-evmauth-securityreview.pdf)

### Taxonomy

- `severity/high`
- `sector/token`
- `platform/trailofbits`

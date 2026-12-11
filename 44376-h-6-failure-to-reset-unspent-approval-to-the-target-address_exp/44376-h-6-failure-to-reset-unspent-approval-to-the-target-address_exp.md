# Oku — Failure to reset unspent approval to the target address wipes the contract balance

> **Vulnerability classes:** vuln/approval/residual · vuln/logic/direct-drain · vuln/access/untrusted-target

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/44376-h-6-failure-to-reset-unspent-approval-to-the-target-address_exp.sol](test/44376-h-6-failure-to-reset-unspent-approval-to-the-target-address_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/44376-h-6-failure-to-reset-unspent-approval-to-the-target-address.md -->
<!-- date: 2024-11 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `sector/oracle` · `sector/token` · `platform/sherlock` · `has/github` · `has/poc` · `severity/high` · `impact/loss-of-funds/direct-drain` · genome: `wrong-condition` · `direct-drain` · `fot-slippage` · `oracle-freshness`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — residual ERC20 allowance on an untrusted fill target lets an attacker drain other users' pending-order inventory |
| **Protocol** | [Oku Custom Order Types](https://github.com/sherlock-audit/2024-11-oku) — `OracleLess.execute` |
| **Vulnerable code** | `OracleLess.execute` — `order.tokenIn.safeApprove(target, order.amountIn)` with no post-call zeroing |
| **Bug class** | Residual approval / untrusted-target drain |
| **Finding** | Sherlock — 2024-11-oku · #44376 (H-6) · reporter **0x0x0xw3** |
| **Report** | [2024-11-oku-judging](https://github.com/sherlock-audit/2024-11-oku-judging) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/44376-h-6-failure-to-reset-unspent-approval-to-the-target-address.md) |
| **Status** | Audit finding. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `execute` approves an arbitrary `target` for the full `order.amountIn`.
2. The target call need only move 1 wei of tokenIn / tokenOut to pass the
   minAmountOut / over-spend checks.
3. Residual allowance is **never** set to zero; the order creator is refunded
   unspent tokenIn, so inventory of *other* orders remains in the vault.
4. The malicious target later `transferFrom`s the residual against the vault,
   wiping pending-order balances.

---

## The vulnerable code

```solidity
//approve
order.tokenIn.approve(target, order.amountIn); // @> VULN: never reset after call

//perform the call
(bool success, bytes memory reason) = target.call(txData);
// MISSING: order.tokenIn.approve(target, 0);
```

**Fix (per report):**

```diff
+      order.tokenIn.safeApprove(target, 0);
```

---

## Root cause

Approvals to untrusted fill targets are not scoped to the amount actually
spent. Combined with refunding unspent tokenIn to the order creator, residual
allowance becomes a free option on the vault's remaining inventory.

## Preconditions

- Pending orders leave tokenIn inventory in the vault.
- Attacker can create an order and choose the fill `target`.

## Attack walkthrough

1. Victim creates a 100e18 tokenIn order (inventory sits in OracleLess).
2. Attacker creates a 100e18 order, fills via malicious target that pulls 1 wei
   and returns 1 wei tokenOut.
3. Residual allowance ≈ 100e18 − 1 remains for the target against the vault.
4. `spendAllowance` drains leftover into the attacker — wiping victim inventory.

## Diagrams

```mermaid
sequenceDiagram
  participant V as Victim
  participant OL as OracleLess
  participant M as MaliciousTarget
  participant A as Attacker

  V->>OL: createOrder 100e18 tokenIn
  A->>OL: createOrder 100e18 tokenIn
  A->>OL: fillOrder target=M
  OL->>OL: approve M for amountIn
  OL->>M: call txData
  M->>OL: transferFrom 1 wei
  Note over OL,M: residual allowance ~amountIn-1 remains
  M->>OL: transferFrom residual
  OL-->>A: vault inventory drained
```

## Impact

Entire vault tokenIn balance (all pending orders of the approved token) can be
stolen by repeating the residual-allowance drain.

## Fix

**Revoke the fill target's unspent tokenIn allowance right after the call.** `execute()` gains one
statement after `target.call(txData)`: `order.tokenIn.approve(target, 0)`. The approval before the
call is unchanged (the comments around it are updated); the storage layout and the interface are as
before. This is the fix Oku shipped for this finding
([gfx-labs/oku-custom-order-types commit c753e13](https://github.com/gfx-labs/oku-custom-order-types/commit/c753e13a4a6003007e892451e2774391e4adcf0c),
part of [PR #1](https://github.com/gfx-labs/oku-custom-order-types/pull/1)).

```diff
         //approve
-        order.tokenIn.approve(target, order.amountIn); // @> VULN: approval granted to untrusted target and NEVER reset to 0 after the call
-        // FIX: after the call below, order.tokenIn.approve(target, 0);
+        order.tokenIn.approve(target, order.amountIn); // approval to the untrusted target, for this fill only
+        // FIX: whatever the target did not spend is revoked right after the call (below)
 
         //perform the call
         (bool success, bytes memory reason) = target.call(txData);
 
         if (!success) {
             revert TransactionFailed(reason);
         }
 
-        // MISSING: order.tokenIn.approve(target, 0);
+        order.tokenIn.approve(target, 0); // FIX: revoke the unspent allowance, no residual approval survives the fill
 
         uint256 finalTokenIn = order.tokenIn.balanceOf(address(this));
```

**Why it stops the exploit.** The attack needs the allowance the malicious target did not use. In the
vulnerable run the target pulls 1 wei of the 100e18 it was approved for, keeps an allowance of
99999999999999999999 on OracleLess, and uses it to pull the victim's inventory: the attacker receiver
ends with 199999999999999999998 tokenIn and the vault keeps 1 wei. With the fix the allowance is 0 when
the fill returns. The run's own check `require(leftover >= VICTIM_AMOUNT - 1)` reverts with
`residual allowance missing` and the whole run is rolled back (attacker receiver: 0 tokenIn). Replaying
the same calls one by one, the attacker only gets back their own unspent 100e18 - 1, the drain call
`transferFrom` reverts with `allow`, and the victim's 100e18 stays in the vault.

**Provenance.** Sherlock marked issue #745 fixed in Oku's PR #1. Commit c753e13 adds
`safeDecreaseAllowance(target, allowance(this, target))` after `target.call` in `OracleLess.execute`,
which sets the allowance to 0; the report recommends the same thing as `safeApprove(target, 0)`. The
commit also zeroes the allowance before approving, because it switched the approval to
`safeIncreaseAllowance`; the reduced contract here keeps its absolute `approve(target, amountIn)`, so
that half is not needed. The mock token has no `decreaseAllowance`, so the reset is written as
`approve(target, 0)`, the call OpenZeppelin's `safeDecreaseAllowance` makes.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/44376-h-6-failure-to-reset-unspent-approval-to-the-target-address.sol](patch/src/test/44376-h-6-failure-to-reset-unspent-approval-to-the-target-address.sol);
[test/44376-h-6-failure-to-reset-unspent-approval-to-the-target-address_patch.sol](test/44376-h-6-failure-to-reset-unspent-approval-to-the-target-address_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: residual allowance 99999999999999999999; attacker receiver ends with 199999999999999999998 tokenIn, vault keeps 1 wei |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `residual allowance missing`; replayed step by step, the target's allowance is 0, the drain reverts with `allow`, the vault keeps the victim's 100e18 |
| `test_patched_honestFillsStillWork` (functionality) | PASS: a full fill pays 200e18 tokenOut; a partial fill (30e18 of 50e18 spent) pays 45e18 and refunds 20e18; the target's allowance is 0 after both |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the `approve(target, 0)` that runs right
after the fill target's call.

## Sources

- [AuditVault finding #44376](https://github.com/Auditware/AuditVault/blob/main/findings/44376-h-6-failure-to-reset-unspent-approval-to-the-target-address.md)
- [Sherlock 2024-11-oku judging](https://github.com/sherlock-audit/2024-11-oku-judging/issues/745)
- Reduced source: [sherlock-audit/2024-11-oku](https://github.com/sherlock-audit/2024-11-oku) `oku-custom-order-types/contracts/automatedTrigger/OracleLess.sol` (execute approval path)

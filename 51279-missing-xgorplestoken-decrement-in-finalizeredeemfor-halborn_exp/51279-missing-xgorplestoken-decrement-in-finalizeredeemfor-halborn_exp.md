# Gorples — missing `xBorpaBalances` decrement in `finalizeRedeemFor`

> **Vulnerability classes:** vuln/accounting/missing-decrement · vuln/redeem/double-claim · genome: wrong-condition · direct-drain

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`**.
> Full trace: [output.txt](output.txt). PoC:
> [test/51279-missing-xgorplestoken-decrement-in-finalizeredeemfor-halborn_exp.sol](test/51279-missing-xgorplestoken-decrement-in-finalizeredeemfor-halborn_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/51279-missing-xgorplestoken-decrement-in-finalizeredeemfor-halborn.md -->
<!-- date: 2024-07 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/halborn` · `has/github` · `has/poc` · `severity/high` · `sector/token` · genome: `wrong-condition` · `direct-drain` · `reentrancy-guard` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — after SYSTEM finalizes a redeem for a user, their internal `xBorpaBalances` stays inflated so they can redeem again and extract more Gorples than they converted |
| **Protocol** | [Gorples / Entangle](https://www.halborn.com/audits/entangle-labs/gorples-evm-contracts-revision) — `xGorplesToken` |
| **Vulnerable code** | `finalizeRedeemFor` — missing `xBorpaBalances[_for] -= amount` that `finalizeRedeem` performs |
| **Bug class** | Incomplete state update on alternate code path |
| **Finding** | Halborn — Gorples EVM Contracts Revision · #51279 |
| **Report** | [halborn.com/audits/entangle-labs/gorples-evm-contracts-revision](https://www.halborn.com/audits/entangle-labs/gorples-evm-contracts-revision) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/51279-missing-xgorplestoken-decrement-in-finalizeredeemfor-halborn.md) |
| **Status** | Audit finding — fixed by adding the missing decrement. Local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `finalizeRedeem` correctly does `xBorpaBalances[msg.sender] -= xAmount` then pays Gorples.
2. `finalizeRedeemFor` pays via `_easyFinalizeRedeem` but **never** decrements `xBorpaBalances`.
3. User converts 1000 once, SYSTEM finalizes, balance stays 1000 → user redeems again → second payout.
4. HARM: 2000 Gorples extracted from a single 1000 convert.

---

## The vulnerable code

```solidity
function finalizeRedeemFor(address _for) external onlyRole(SYSTEM) {
    uint256 len = userRedeems[_for].length;
    while (len > 0) {
        RedeemInfo storage _userRedeem = userRedeems[_for][len - 1];
        bool finalized = _easyFinalizeRedeem(_for, _userRedeem.xBorpaAmount, _userRedeem.endTime); // @> VULN
        // missing: xBorpaBalances[_for] -= _userRedeem.xBorpaAmount;
        ...
    }
}
```

## Root cause

Two finalize paths diverged: the user-facing path updates internal balances; the SYSTEM batch path only pays out.

## Preconditions

- User has converted Gorples → x tokens and queued a redeem.
- SYSTEM role calls `finalizeRedeemFor` (normal ops path).

## Attack walkthrough

1. User converts 1000 Gorples → `xBorpaBalances = 1000`.
2. User queues redeem of 1000; SYSTEM finalizes → user receives 1000 Gorples, balance still 1000.
3. User queues and finalizes again → second 1000 Gorples.
4. **HARM:** double extraction against vault inventory.

## Diagrams

```mermaid
flowchart TD
    A["convert 1000"] --> B["xBorpaBalances = 1000"]
    B --> C["redeem 1000"]
    C --> D["finalizeRedeemFor"]
    D --> E["pays 1000 Gorples"]
    D --> F["xBorpaBalances still 1000"]
    F --> G["redeem again"]
    G --> H["second 1000 Gorples payout"]
```

## Impact

Protocol inventory drained; users can extract more underlying than they deposited via the SYSTEM finalize path.

## Sources

- [AuditVault finding #51279](https://github.com/Auditware/AuditVault/blob/main/findings/51279-missing-xgorplestoken-decrement-in-finalizeredeemfor-halborn.md)
- [Halborn report — Gorples](https://www.halborn.com/audits/entangle-labs/gorples-evm-contracts-revision)
- Remediation: [Entangle-Protocol/gorples-evm#73](https://github.com/Entangle-Protocol/gorples-evm/pull/73/commits/8933586fc324d8e69fbdf00c816817909c50a061)
- Quoted source: [xGorplesToken.sol](https://github.com/Entangle-Protocol/gorples-evm/blob/main/contracts/xGorplesToken.sol#L368)

## Fix

**Decrement `xBorpaBalances` when `finalizeRedeemFor` pays a matured redeem.** When a queued redeem finalizes, `finalizeRedeemFor` now subtracts `_userRedeem.xBorpaAmount` from `xBorpaBalances[_for]` before deleting the queue entry, using the same assignment `finalizeRedeem` already performs. Storage layout and the external interface are unchanged. Halborn's remediation plan records this as the shipped fix ([commit 8933586](https://github.com/Entangle-Protocol/gorples-evm/pull/73/commits/8933586fc324d8e69fbdf00c816817909c50a061)): the missing decrement line was added to `finalizeRedeemFor`.

```diff
             if (finalized) {
+                xBorpaBalances[_for] = xBorpaBalances[_for] - _userRedeem.xBorpaAmount; // FIX: same decrement finalizeRedeem performs
                 _deleteRedeemEntry(len - 1, _for);
             }
```

**Why it stops the exploit.** The user converts 1000 Gorples once, queues a redeem, and SYSTEM `finalizeRedeemFor` pays 1000 Gorples. On the original code `xBorpaBalances[user]` stays 1000, so the user redeems again and extracts 2000 Gorples. With the fix the first finalize sets the balance to 0. `run()` then hits `require(xBorpaBalances[user] == 1000, "balance should still be inflated")` and reverts, so the second redeem never runs. Replaying convert → redeem → `finalizeRedeemFor` on the patched vault pays 1000 once, leaves `xBorpaBalances` at 0, and a second `redeem(1000)` reverts with `insufficient x balance`. The vault keeps the unused extra 1000 Gorples.

**Provenance.** Halborn recommended adding the missing decrement to `finalizeRedeemFor`. The finding's remediation plan records **SOLVED**: that line was added, with remediation hash `Entangle-Protocol/gorples-evm` pull 73 commit 8933586. That GitHub repository currently returns 404, so the shipped line could not be re-read. The patch uses the same assignment form as `finalizeRedeem` (`xBorpaBalances[_for] = xBorpaBalances[_for] - amount`) and applies it only when `_easyFinalizeRedeem` returns true, before the queue entry is deleted.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/51279-missing-xgorplestoken-decrement-in-finalizeredeemfor-halborn.sol](patch/src/test/51279-missing-xgorplestoken-decrement-in-finalizeredeemfor-halborn.sol); [test/51279-missing-xgorplestoken-decrement-in-finalizeredeemfor-halborn_patch.sol](test/51279-missing-xgorplestoken-decrement-in-finalizeredeemfor-halborn_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: user holds 2000 Gorples after converting 1000; `xBorpaBalances` stays 1000 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `balance should still be inflated`; after one SYSTEM finalize the user holds 1000 Gorples, `xBorpaBalances` is 0, vault keeps 1000 |
| `test_patched_finalizeRedeemForPaysOnceAndZerosBalance` (functionality) | PASS: SYSTEM finalize pays 1000 and zeros the balance; a second redeem reverts; `finalizeRedeem` still pays and zeros |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `XGorplesToken`. "Go to the fix" stops on the `xBorpaBalances[_for]` decrement that now runs when the redeem finalizes.

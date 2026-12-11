# Astrolab — Accounts not properly removed from roles upon revoking

> **Vulnerability classes:** vuln/access-control/broken-logic · privilege-escalation/role-bypass · known-pattern

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking_exp.sol](test/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking.md -->
<!-- date: 2024-06 -->

**AuditVault taxonomy:** `severity/high` · `sector/bridge` · `access-roles` · `access-control/broken-logic` · `privilege-escalation/role-bypass` · `known-pattern` · `single-tx` · `redesign-logic` · `blast-radius/single-user`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — revoked admins retain `hasRole` and can still drain privileged paths |
| **Protocol** | Astrolab (AsSequentialSet / role members) |
| **Vulnerable code** | `AsSequentialSet.remove` — does not clear `index[o]` |
| **Bug class** | Broken set membership after revoke (stale index) |
| **Finding** | Pashov Audit Group · Astrolab · #58098 |
| **Report** | [pashov/audits Astrolab](https://github.com/pashov/audits/blob/master/team/md/Astrolab-security-review.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking.md) |
| **Status** | Audit finding. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Roles are stored in `AsSequentialSet.Set` (`data[]` + 1-based `index` map).
2. `remove(o)` reads `index[o]` and calls `removeAt`, but **never sets `index[o] = 0`**.
3. `has(o)` returns true when `index[o] > 0 && index[o] <= data.length`.
4. After removing a non-last member (swap-and-pop), the revoked account's index stays in range → `hasRole` still true.
5. A "revoked" admin can still call `adminWithdraw` and drain the treasury. Fix: `q.index[o] = 0` before `removeAt`.

---

## The vulnerable code

```solidity
function remove(Set storage q, bytes32 o) internal {
    uint32 i = q.index[o];
    // FIX: q.index[o] = 0;
    require(i > 0, "Element not found");
    removeAt(q, i - 1); // @> VULN
}

function has(Set storage q, bytes32 o) internal view returns (bool) {
    return q.index[o] > 0 && q.index[o] <= q.data.length;
}
```

---

## Root cause

Membership is decided by the **index map**, not by scanning `data`. Clearing an array slot / popping without zeroing `index[o]` leaves a stale positive index. After a non-last removal, `data.length` still satisfies `index[o] <= length`, so `has` lies.

## Preconditions

- At least two members in the role set.
- Revoke targets a non-last member (typical ownership handoff: first admin renounces after granting the second).

## Attack walkthrough

1. `OldAdmin` is sole `DEFAULT_ADMIN` (index 1); vault holds 1000 tokens.
2. Grant `NEW_ADMIN` (index 2).
3. `OldAdmin.revokeSelf()` — intended full handoff.
4. `hasRole(OldAdmin)` remains **true** (stale index).
5. `OldAdmin.drain` succeeds → 1000 tokens stolen.

## Diagrams

```mermaid
sequenceDiagram
    participant Old as OldAdmin
    participant Vault as RoleVault
    participant Set as AsSequentialSet
    Old->>Vault: grantRole NEW_ADMIN
    Old->>Vault: revokeRole self
    Vault->>Set: remove oldAdmin
    Note over Set: index not cleared
    Old->>Vault: adminWithdraw treasury
    Vault-->>Old: 1000 tokens sent
```

## Impact

Critical roles (including default admin) can be "revoked" while retaining full privileges. Ownership transfers and emergency revocations fail silently from an access-control perspective; the old principal can continue privileged operations including fund extraction.

## Fix

**Clear the removed member's index in AsSequentialSet.remove.** `remove()` now sets
`index[o] = 0` before it removes the element, the line Astrolab added after the audit
([fixes-review commit f34c311](https://github.com/AstrolabDAO/strats/blob/f34c311f3c5fe6adac4522a9f2a9ead75b8d639a/src/libs/AsSequentialSet.sol#L141-L146)).
`removeAt()` also writes the new index of the member that swap-and-pop moves into the freed
slot, so the members that stay keep their role. Storage layout and the interface are unchanged.

```diff
     function remove(Set storage q, bytes32 o) internal {
         uint32 i = q.index[o];
-        // FIX: q.index[o] = 0;
+        q.index[o] = 0; // FIX: clear the removed member's index, so has() is false after revoke
         require(i > 0, "Element not found");
-        removeAt(q, i - 1); // @> VULN: index[o] never cleared — has() still true after remove of non-last member
+        removeAt(q, i - 1);
     }
 
     function removeAt(Set storage q, uint256 i) internal {
         require(i < q.data.length, "Index out of bounds");
         if (i < q.data.length - 1) {
             delete q.data[i];
             q.data[i] = q.data[q.data.length - 1];
+            q.index[q.data[i]] = uint32(i + 1); // FIX: the member moved into slot i keeps a valid index
         }
         q.data.pop();
     }
```

**Why it stops the exploit.** The drain works only because `hasRole(DEFAULT_ADMIN, OldAdmin)` is
still true after `revokeSelf`: its stale index 1 is within `data.length` (1) once NEW_ADMIN has
been swapped into its slot. With the fix that index is 0, `has()` returns false, and the PoC's
`require(stillHasRole, "role should still stick (bug)")` reverts, rolling back the whole run:
OldAdmin gets 0 AST. Replaying the same steps by hand, `adminWithdraw` from the revoked admin
reverts with `not admin` and the vault keeps its 1000 AST, while NEW_ADMIN still holds the role.

**Provenance.** Pashov's recommendation is the single `q.index[o] = 0;` line in `remove()`, and
that is the only change Astrolab's fixes-review commit f34c311 makes to `AsSequentialSet.sol`
(compared with the audited commit afe24b3). On its own it leaves `removeAt()` as it was, so the
member moved into the freed slot keeps its old index, which now exceeds `data.length`: in this
PoC NEW_ADMIN would fail `hasRole` and the vault would be left with no admin. The patch therefore
adds the moved member's index update in `removeAt()` as well (the PoC's own `FixedSet` control
does the same).

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking.sol](patch/src/test/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking.sol);
[test/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking_patch.sol](test/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_revokedAdminKeepsRoleAndDrains` (control, original code) | PASS: the revoked admin still has the role and drains 1000 AST; the vault is empty |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `role should still stick (bug)`; replayed by hand, the drain reverts `not admin` and the vault keeps 1000 AST |
| `test_patched_handoffKeepsNewAdmin` (functionality) | PASS: after the handoff the new admin keeps the role, withdraws 400 AST, and can re-grant and revoke the old admin |
| `test_patched_membershipConsistentAfterRemovals` (functionality) | PASS: removing the middle, first and last of four members removes exactly that member; a removed member can be added back |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed set. "Go to the fix" stops on the line in `remove()` that clears
the revoked admin's index.

## Sources

- [AuditVault finding #58098](https://github.com/Auditware/AuditVault/blob/main/findings/58098-h-01-accounts-not-properly-removed-from-roles-upon-revoking.md)
- [Pashov Astrolab security review](https://github.com/pashov/audits/blob/master/team/md/Astrolab-security-review.md)
- PoC gist referenced in finding: [thangtranth/685dd8fa…](https://gist.github.com/thangtranth/685dd8fa7faae141cdd2b1d0061b16f5)
- Reduced source: Astrolab `AsSequentialSet.sol` `remove` / `has` as quoted in the report

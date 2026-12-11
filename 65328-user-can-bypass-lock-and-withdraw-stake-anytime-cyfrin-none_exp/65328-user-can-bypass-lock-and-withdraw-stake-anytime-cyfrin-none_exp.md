# Statusl — bypass stake lock via leave + migrateToVault

> **Vulnerability classes:** wrong-condition · indirect-loss · reward-accounting

> **Reproduction:** self-contained Foundry PoC with only `forge-std`.
> Full trace: [output.txt](output.txt). PoC:
> [test/65328-user-can-bypass-lock-and-withdraw-stake-anytime-cyfrin-none_exp.sol](test/65328-user-can-bypass-lock-and-withdraw-stake-anytime-cyfrin-none_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65328-user-can-bypass-lock-and-withdraw-stake-anytime-cyfrin-none.md -->
<!-- date: 2026-01 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/cyfrin` · `has/github` · `has/poc` · `severity/high` · `sector/staking` · genome: `wrong-condition` · `indirect-loss` · `reward-accounting`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — max-lock stake withdrawable immediately; up to 3x unfair reward share |
| **Protocol** | [Status Network / Statusl](https://github.com/status-im/status-network-monorepo) |
| **Vulnerable code** | `StakeManager.leave` + `migrateToVault` / `StakeVault.migrateFromVault` |
| **Bug class** | Missing `hasLeft` guard on migration target |
| **Finding** | Cyfrin Statusl2 v2.0, 2026-01-05 · #65328 · Samuraii77 |
| **Report** | [Cyfrin report](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-05-cyfrin-statusl2-v2.0.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65328-user-can-bypass-lock-and-withdraw-stake-anytime-cyfrin-none.md) |
| **Status** | Fixed in `fb6c8ef` |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Stake with a multi-year lock for max multiplier.
2. `leave()` zeros `stakedBalance` but does not permanently ban the vault as a migrate target.
3. An empty vault migrates onto the left vault and overwrites `lockUntil` with 0.
4. Withdraw the full stake immediately.
5. HARM: lock bypass — max rewards with no lock downside.

---

## The vulnerable code

```solidity
_unstake(vault.stakedBalance, vault); // @> VULN: leave without blocking migrate-to
// ...
if (vaultOwners[migrateTo] == address(0)) revert; // @> VULN: no hasLeft check
if (vaultData[migrateTo].stakedBalance > 0) revert;
// ...
lockUntil = data.lockUntil; // @> VULN: empty source clears lock
```

**Fix:** disallow migrating to (or from) a vault with `hasLeft == true`.

---

## Root cause

Migration only checks registration and zero staked balance. A vault that has left is empty and still registered, so it accepts a migrate that writes `lockUntil = 0`.

---

## Preconditions

- User can create multiple vaults and call leave/migrate.
- Stake locked for a long period.

---

## Attack walkthrough

1. Stake 1000 tokens with a 4-year lock on vault A.
2. Create empty vault B.
3. `leave` on A — stake accounting cleared, tokens return to vault, `hasLeft` set but unused by migrate.
4. B migrates to A with zero lock metadata → A.`lockUntil = 0`.
5. Withdraw full stake from A immediately.

---

## Diagrams

```mermaid
sequenceDiagram
    participant U as User
    participant A as LockedVault
    participant B as EmptyVault
    participant M as StakeManager
    U->>A: stake 1000, lock 4y
    U->>A: leave
    A->>M: leave zeros stakedBalance
    U->>B: migrateToVault(A)
    B->>M: migrateToVault
    M->>A: migrateFromVault lockUntil=0
    U->>A: withdraw 1000
```

---

## Impact

Users take max lock multiplier (6x vs 2x unlocked) then exit instantly, diluting honest locked stakers' rewards.

---

## Fix

**Refuse to migrate onto a vault that has left.** `migrateToVault` now reverts with
`InvalidMigrationTarget` when the target's `hasLeft` flag is set. This is the fix Status
shipped ([status-network-monorepo@fb6c8ef](https://github.com/status-im/status-network-monorepo/commit/fb6c8ef112477f831067edaf3abd3aa82b0503d9)).
One line changes; no storage, interface or other function does.

```diff
     function migrateToVault(address migrateTo) external {
         require(trusted[msg.sender], "codehash");
-        // FIX: revert if vaultData[migrateTo].hasLeft (or source hasLeft)
+        if (vaultData[migrateTo].hasLeft) revert("InvalidMigrationTarget"); // FIX: a vault that has left can't be migrated to
 
         if (vaultOwners[migrateTo] == address(0)) {
```

**Why it stops the exploit.** The attack relies on a vault that has left still being a valid
migration target, so the empty vault's `migrateFromVault` call can write `lockUntil = 0` over the
4-year lock. `leave()` sets `hasLeft` on the locked vault, so with the fix the empty vault's
`migrateToVault` reverts with `InvalidMigrationTarget` before `migrateFromVault` runs. The lock
stays at 4 years, the 1000 SNT stay in the locked vault, and `withdraw` still reverts with
`locked`; in the PoC the whole `run()` reverts and nothing is withdrawn.

**Provenance.** Cyfrin recommended disallowing migration to a vault with `hasLeft == true`;
Status shipped that check in `StakeVault.migrateToVault`
(`if (migrateTo == address(this) || StakeVault(migrateTo).hasLeft()) revert StakeVault__InvalidMigrationTarget();`)
and Cyfrin verified it. In this reduced PoC the `hasLeft` flag lives in `StakeManager`'s
`VaultData`, not on the vault, so the same check sits in `StakeManager.migrateToVault`, on the
line that held the PoC's `FIX` placeholder. The shipped fix only blocks a left vault as the
*target*; it does not add a check on the source vault, so neither does this patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65328-user-can-bypass-lock-and-withdraw-stake-anytime-cyfrin-none.sol](patch/src/test/65328-user-can-bypass-lock-and-withdraw-stake-anytime-cyfrin-none.sol);
[test/65328-user-can-bypass-lock-and-withdraw-stake-anytime-cyfrin-none_patch.sol](test/65328-user-can-bypass-lock-and-withdraw-stake-anytime-cyfrin-none_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: 4-year lock cleared to 0, all 1000 SNT withdrawn at once |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InvalidMigrationTarget`; stepped through, the lock is kept, `withdraw` reverts with `locked`, 1000 SNT stay in the vault |
| `test_patched_migrationToFreshVaultStillWorks` (migration still works) | PASS: a staked vault that has not left moves its lock and 1000 SNT deposit to a fresh vault; the lock still applies there |
| `test_patched_leaveAndWithdrawAfterLockStillWork` (leave still works) | PASS: `leave()` returns the 1000 SNT to the vault, which can withdraw them once the lock expires |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the new `hasLeft` check in
`StakeManager.migrateToVault`, where the empty vault's migration now reverts.

---

## Sources

- [AuditVault finding #65328](https://github.com/Auditware/AuditVault/blob/main/findings/65328-user-can-bypass-lock-and-withdraw-stake-anytime-cyfrin-none.md)
- [Cyfrin Statusl2 v2.0](https://github.com/solodit/solodit_content/blob/main/reports/Cyfrin/2026-01-05-cyfrin-statusl2-v2.0.md)
- Fix: [status-network-monorepo@fb6c8ef](https://github.com/status-im/status-network-monorepo/commit/fb6c8ef112477f831067edaf3abd3aa82b0503d9)

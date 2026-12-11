# Munchables — Malicious user can call lockOnBehalf to repeatedly extend a user's unlockTime

> **Vulnerability classes:** vuln/access-control/missing-authorization · vuln/dos/griefing · vuln/loss-of-funds/locked-funds

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend.sol](test/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend.md -->
<!-- date: 2024-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — anyone can permanently grief any other user's `LockManager` state via an unconsented, near-zero-cost "donation," either delaying their withdrawal indefinitely or blocking their ability to lower their preferred lock duration |
| **Protocol** | [Munchables](https://munchables.game) — an NFT/staking game where users lock tokens (ETH/ERC20) for a chosen duration to earn in-game benefits |
| **Vulnerable code** | `LockManager.lockOnBehalf` — resets the **receiver's** `lockedToken.unlockTime` with no access control and no minimum `_quantity` |
| **Bug class** | Missing access control on a function that mutates another user's security-relevant state, with no minimum-value requirement to raise attacker cost |
| **Finding** | Code4rena — Munchables, 2024-05 · #33594 · reporter **3** |
| **Report** | [code4rena.com/reports/2024-05-munchables](https://code4rena.com/reports/2024-05-munchables) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend.md) |
| **Status** | Audit finding — caught in review (not exploited on-chain). Munchables confirmed and fixed by restricting `lockOnBehalf` to the `MigrationManager` contract only. Reproduced here as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. This
reduction reproduces the report's own **second** demonstrated attack vector
verbatim — a stranger's unconsented donation blocking the victim's
`setLockDuration` call — because it is provable within a single, cheatcode-free
transaction (the report's *first* vector requires real wall-clock time to
elapse between griefing calls, which a single-block local synthetic cannot
model). Both vectors share the exact same root cause and the exact same
blamed line.

---

## TL;DR

1. `LockManager.lockOnBehalf(tokenContract, quantity, onBehalfOf)` lets
   **any** caller donate tokens "on behalf of" **any** other address — with
   **no access control** and **no minimum `quantity`** (0 is accepted).
2. It unconditionally resets `lockedTokens[onBehalfOf][tokenContract].unlockTime
   = block.timestamp + lockDuration` — the **receiver's** unlock time, not the
   caller's.
3. `setLockDuration` refuses to shorten a user's preferred lock duration if
   doing so would put the new unlock time before the currently recorded
   `unlockTime`.
4. So a stranger can donate a single unit of value to a victim and
   permanently prevent that victim from ever lowering their own preferred
   lock duration — or, given time between calls, keep pushing the victim's
   real withdrawal date further and further into the future.
5. **The attacker risks nothing of value to inflict this: `quantity` can be
   as low as they like, and there is no cost to calling the function
   repeatedly.**

---

## The vulnerable code

The blamed line, resetting the receiver's unlock time unconditionally
(verbatim, from the finding):

```solidity
lockedToken.unlockTime = uint32(block.timestamp) + uint32(_lockDuration);
```

The companion check this line poisons, blocking the victim's own attempt to
shorten their preferred duration (verbatim, from the finding):

```solidity
if (
    uint32(block.timestamp) + uint32(_duration) <
    lockedTokens[msg.sender][tokenContract].unlockTime
    ) {
    revert LockDurationReducedError();
    }
```

## Root cause

`lockOnBehalf` is meant to let users "gift" locked tokens to others, but it
reuses the exact same unlock-time-setting logic as a user locking their own
tokens — without distinguishing "I am extending MY OWN lock because I just
added more of MY OWN tokens" from "a stranger just changed MY unlock time
without asking me." Any state that gates a user's own future actions
(`unlockTime` gating `setLockDuration` and `withdraw`) must never be
writable by an unauthorized third party, especially not for the price of a
near-zero donation.

## Preconditions

- None beyond the vulnerable function being publicly callable, which it is
  by design (that is the entire point of "locking on behalf of" someone).
- The victim must have (or later acquire) a `LockManager` slot for the
  targeted `tokenContract` — trivially true for anyone who has ever locked,
  or who is about to lock, that token.

## Attack walkthrough

From [output.txt](output.txt):

1. **Control:** Alice has never locked anything (`unlockTime == 0`). She
   calls `setLockDuration(1 hour)` to set her preferred future lock duration
   — it succeeds, since `block.timestamp + 1 hour` is never less than an
   unlock time of `0`.
2. A stranger calls `lockOnBehalf(token, 1, alice)` — donating a single unit
   of value on Alice's behalf, something Alice never asked for and never
   consented to. This resets `lockedTokens[alice].unlockTime` to
   `block.timestamp + 30 days`.
3. Alice retries the **exact same** `setLockDuration(1 hour)` call that
   succeeded moments ago. It now **reverts**, because `block.timestamp + 1
   hour` is far less than the 30-day unlock time the stranger just imposed
   on her.
4. **HARM:** a stranger's unconsented, essentially free donation permanently
   blocks Alice from lowering her own preferred lock duration — a state
   change that is entirely hers to make, until someone else made it
   impossible.

## Diagrams

```mermaid
flowchart TD
    A["Alice has never locked anything -- unlockTime = 0"] --> B["Control: Alice calls setLockDuration(1 hour)"]
    B --> C["Succeeds -- nothing blocks her yet"]
    C --> D["A stranger calls lockOnBehalf(token, 1, alice)"]
    D --> E["VULN: lockedTokens[alice].unlockTime = now + 30 days"]
    E --> F["Alice retries setLockDuration(1 hour)"]
    F --> G{"now + 1 hour < unlockTime (30 days out)?"}
    G -- yes --> H["revert LockDurationReducedError"]
    H --> I["Harm: Alice is permanently griefed out of her own state change"]
```

```mermaid
sequenceDiagram
    participant Alice
    participant Stranger as Attacker (stranger)
    participant LM as LockManager

    Alice->>LM: setLockDuration(1 hour)
    LM-->>Alice: succeeds (unlockTime was 0)
    Stranger->>LM: lockOnBehalf(token, 1, alice)  #59 VULN: no access control, quantity=1
    LM->>LM: lockedTokens[alice].unlockTime = now + 30 days
    Alice->>LM: setLockDuration(1 hour)  #59 same call as before
    LM--xAlice: revert LockDurationReducedError
```

## Impact

- Any user can be permanently blocked from lowering their preferred lock
  duration by a stranger they never interacted with, for the cost of a
  near-zero "donation."
- With repeated calls timed shortly before a victim's existing `unlockTime`
  elapses (the report's first attack vector, which additionally requires
  real wall-clock time to pass between calls), the same root cause lets an
  attacker indefinitely delay a victim's ability to withdraw tokens they have
  already locked — a direct, ongoing denial of access to the victim's own
  funds.
- Because `lockOnBehalf` has no minimum quantity, the attacker's cost is
  effectively zero regardless of which variant they run, making this
  trivially repeatable against any number of victims.

## Fix

**Restrict lockOnBehalf to the MigrationManager.** `lockOnBehalf` now reverts with
`UnauthorisedError` unless the caller is the MigrationManager, so no stranger can write
another user's `unlockTime` or `lockDuration`. Nothing else changes: the `LockedToken` layout,
`lock`, `setLockDuration` and `withdraw` are untouched, and the function keeps its signature.
This is the fix Munchables shipped: the sponsor wrote "We locked the lockOnBehalf function to
only be called by the MigrationManager"
([issue #115](https://github.com/code-423n4/2024-05-munchables-findings/issues/115#issuecomment-2140973480)),
and the [later LockManager](https://github.com/code-423n4/2024-07-munchables/blob/main/src/managers/LockManager.sol#L278-L294)
carries `onlyConfiguredContract(StorageKey.MigrationManager)` on `lockOnBehalf`.

```diff
-    /// @notice Donate tokens "on behalf of" an arbitrary recipient. Verbatim
-    ///         reduction of the report's blamed line: no access control, no
-    ///         minimum quantity, and it unconditionally resets the
-    ///         RECEIVER's unlockTime -- not the caller's.
+    /// @notice Stands in for configStorage.getAddress(StorageKey.MigrationManager), set by the protocol admin.
+    address public constant MIGRATION_MANAGER = address(uint160(uint256(keccak256("munchables.MigrationManager"))));
+    /// @notice Lock tokens on behalf of a user being migrated. Only the
+    ///         MigrationManager may call it, so no stranger can reset another user's unlockTime.
     function lockOnBehalf(address tokenContract, uint256 quantity, address onBehalfOf) external payable {
+        // FIX: Munchables' onlyConfiguredContract(StorageKey.MigrationManager) guard
+        if (msg.sender != MIGRATION_MANAGER) revert("UnauthorisedError");
         LockedToken storage lockedToken = lockedTokens[onBehalfOf][tokenContract];
         lockedToken.quantity += quantity;
         uint32 _lockDuration = lockedToken.lockDuration == 0 ? DEFAULT_LOCK_DURATION : lockedToken.lockDuration;
         lockedToken.lockDuration = _lockDuration;
-        // @> VULN: resets the RECEIVER's unlockTime. Callable by ANY address,
-        // for ANY other address, with `quantity` as low as 0 -- the caller
-        // gives up nothing to grief the recipient.
+        // Still resets the RECEIVER's unlockTime, but only the trusted migration path reaches this line.
         lockedToken.unlockTime = uint32(block.timestamp) + uint32(_lockDuration);
     }
```

**Why it stops the exploit.** The attack needs a stranger's `lockOnBehalf(token, 1, alice)` to
push Alice's `unlockTime` 30 days out. With the fix the attacker's `Exploit` is not the
MigrationManager, so that call reverts with `UnauthorisedError` before `lockedTokens[alice]` is
written and the whole `run()` rolls back. Alice's slot stays empty (quantity 0, `unlockTime` 0),
and her `setLockDuration(1 hours)` still succeeds. The same guard closes the report's other
vector: nobody but the MigrationManager can re-extend a victim's `unlockTime` before it expires.

**Provenance.** The shipped fix (sponsor comment on issue #115; the fix PR in Munchables' repo is
private) puts `onlyConfiguredContract(StorageKey.MigrationManager)` on `lockOnBehalf`, as the
re-audited code in `code-423n4/2024-07-munchables` shows. The reduction has no `ConfigStorage`
and the PoC's `Exploit` deploys the `LockManager` itself, so a deployer-set role would make the
attacker the MigrationManager. The configured address is therefore a constant standing in for
`configStorage.getAddress(StorageKey.MigrationManager)`, and the check is inlined with the
modifier's error name. The report's other suggestions (leave the recipient's lock settings alone,
or a two-step accept) are not what Munchables shipped. The patch only rewrites the comments
around the changed lines, so every line number in the file stays the same.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend.sol](patch/src/test/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend.sol);
[test/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend_patch.sol](test/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend_patch.sol)
runs the same `Exploit` against it.

```bash
cd evm-hack-registry/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_lockOnBehalf_griefsVictimsSetLockDuration` (control, original code) | PASS: a 1-quantity donation sets Alice's `unlockTime` 30 days out and her `setLockDuration(1 hours)` reverts |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `UnauthorisedError`; Alice's quantity, `unlockTime` and `lockDuration` stay 0, and her `setLockDuration(1 hours)` succeeds |
| `test_patched_migrationManagerAndOwnLocksStillWork` (functionality) | PASS: the MigrationManager locks 5 for Alice (30-day default); Bob sets 1 hour, locks 10, cannot withdraw early, withdraws after 1 hour |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed `LockManager`. "Go to the fix" stops on the MigrationManager check
in `lockOnBehalf`, where the stranger's donation reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/33594-h-01-malicious-user-can-call-lockonbehalf-repeatedly-extend.md
- Original report: https://code4rena.com/reports/2024-05-munchables
- Reduced-source provenance: blamed lines and both attack-vector PoCs quoted
  directly from the AuditVault finding (Code4rena 2024-05-munchables,
  `LockManager.lockOnBehalf` / `LockManager.setLockDuration`).

## Taxonomy (AuditVault)

- **genome:** griefing, variant, locked-funds, access-roles, dos-resistance,
  reward-accounting, timestamp-dependence
- **sector:** nft
- **severity:** high

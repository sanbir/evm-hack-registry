# Treasury Vesting — `batchRelease` updates state before transfer, users get nothing

> **Vulnerability classes:** vuln/logic/checks-effects-misapplied · vuln/vesting/skipped-transfer · genome: locked-funds · single-function

> **Reproduction:** self-contained Foundry PoC with **only `forge-std`**.
> Full trace: [output.txt](output.txt). PoC:
> [test/52680-no-token-distribution-in-batchrelease-due-to-premature-state_exp.sol](test/52680-no-token-distribution-in-batchrelease-due-to-premature-state_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/52680-no-token-distribution-in-batchrelease-due-to-premature-state.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/halborn` · `has/poc` · `severity/high` · `sector/token` · genome: `single-function` · `use-reentrancy-guard` · `locked-funds` · `reentrancy-guard` · `timestamp-dependence`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — `batchRelease` marks allocations as fully released but never transfers tokens; users are permanently unpaid |
| **Protocol** | [Treasury Vesting / BlockDAG](https://www.halborn.com/audits/blockdag/treasury-vesting) |
| **Vulnerable code** | `batchRelease` — second loop re-calls `getReleasableAmount` after state update → 0 |
| **Bug class** | Mis-applied checks-effects-interactions (effects before caching transfer amounts) |
| **Finding** | Halborn — BlockDAG Treasury Vesting · #52680 |
| **Report** | [halborn.com/audits/blockdag/treasury-vesting](https://www.halborn.com/audits/blockdag/treasury-vesting) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/52680-no-token-distribution-in-batchrelease-due-to-premature-state.md) |
| **Status** | Audit finding — fixed by combining update+transfer in one loop. Local synthetic PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. Loop 1: for each user, compute releasable, add to `userReleased` / `totalReleased`.
2. Loop 2: recompute releasable — now 0 because loop 1 already credited releases — skip transfers.
3. Accounting says 3000 tokens released; users hold 0; releasable stays 0 forever.
4. HARM: permanent lock / unpaid vesting.

---

## The vulnerable code

```solidity
// Loop 1: update state
userReleased[users[i]][category] += releasable;
...
// Loop 2:
uint256 releasable = getReleasableAmount(users[i], category); // @> VULN returns 0
if (releasable > 0) {
    bdagToken.safeTransferFrom(msg.sender, users[i], releasable);
}
```

## Root cause

Transfer amounts were not cached; CEI was applied by splitting loops without preserving the amounts to send.

## Preconditions

- Users have positive allocations and zero prior `userReleased`.
- Admin calls `batchRelease` for those users.

## Attack walkthrough

1. Allocate 1000 + 2000 to user1/user2.
2. Admin `batchRelease` for both.
3. `totalReleased == 3000` but both balances still 0.
4. **HARM:** users can never claim those tokens via releasable math again.

## Diagrams

```mermaid
flowchart TD
    L1["Loop 1: userReleased += X"] --> Zero["getReleasableAmount now 0"]
    Zero --> L2["Loop 2: if releasable > 0 transfer"]
    L2 --> Skip["condition false #59; no transfer"]
    Skip --> Harm["accounting released #59; users unpaid"]
```

## Impact

Vested tokens never reach users; protocol accounting falsely reports successful release.

## Sources

- [AuditVault finding #52680](https://github.com/Auditware/AuditVault/blob/main/findings/52680-no-token-distribution-in-batchrelease-due-to-premature-state.md)
- [Halborn report — Treasury Vesting](https://www.halborn.com/audits/blockdag/treasury-vesting)

## Fix

**Credit and transfer each user's releasable amount in one loop.** `batchRelease` now reads
`getReleasableAmount`, credits `userReleased` / `categoryVestings` / `totalReleased`, and
transfers that cached amount before moving to the next user. The second loop that re-read
releasable after the credit is gone. Storage layout and the external interface are unchanged.

```diff
-    /// @dev Current (buggy) implementation: two loops — effects then interactions.
+    /// @dev Fixed: one loop credits the cached releasable amount, then transfers it.
     function batchRelease(bytes32 category, address[] calldata users) external {
         require(msg.sender == admin, "admin");
         require(users.length > 0, "Empty users array");
 
-        // First loop: Updates state
+        // Single loop: cache releasable, update state, then transfer that amount.
         for (uint256 i = 0; i < users.length; i++) {
             uint256 releasable = getReleasableAmount(users[i], category); // Returns X tokens
             if (releasable > 0) {
                 userReleased[users[i]][category] += releasable; // Updates state
                 categoryVestings[category].released += releasable;
                 totalReleased += releasable;
-            }
-        }
-
-        // Second loop: Attempts transfers
-        for (uint256 i = 0; i < users.length; i++) {
-            uint256 releasable = getReleasableAmount(users[i], category); // @> VULN: returns 0 because state was updated in loop 1 — transfers never fire
-            // FIX: transfer inside the first loop (or cache releasable amounts) before/when updating state
-            if (releasable > 0) {
-                // This condition is never true after loop 1
+                // FIX: transfer the cached amount; do not re-read getReleasableAmount after the credit
                 bdagToken.transferFrom(msg.sender, users[i], releasable);
             }
         }
```

**Why it stops the exploit.** The harm is that loop 1 credits 1000e18 and 2000e18, then loop 2
re-reads `getReleasableAmount` and sees 0, so `transferFrom` never runs. With the fix the same
`batchRelease` pays user1 1000e18 and user2 2000e18 and sets `totalReleased` to 3000e18. The
run's check that user1 still holds 0 (`require(..., "user1 got tokens (should not)")`) reverts,
the whole run is rolled back, and both users still hold 0 until a later successful release.
Re-running `batchRelease` on that same state after the revert pays both users in full.

**Provenance.** Halborn HAL-01 recommends combining the state updates and token transfers into
a single loop ([Treasury Vesting assessment](https://www.halborn.com/audits/blockdag/blockdag---smart-contract-assessment-bc28cf)).
The report marks the finding Solved on 02/18/2025 and says the suggested mitigation was
implemented by the BlockDAG team. The repository is private, so the V6 source is not available;
this patch applies that recommended single loop to the PoC's reduced contract. The
recommendation's sample also declares a local `uint256 totalReleased` that would shadow the
state variable of the same name; the patch keeps the existing state writes and the PoC's
`transferFrom`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/52680-no-token-distribution-in-batchrelease-due-to-premature-state.sol](patch/src/test/52680-no-token-distribution-in-batchrelease-due-to-premature-state.sol);
[test/52680-no-token-distribution-in-batchrelease-due-to-premature-state_patch.sol](test/52680-no-token-distribution-in-batchrelease-due-to-premature-state_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `totalReleased` is 3000e18, user1 and user2 still hold 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `user1 got tokens (should not)`; after the revert a second `batchRelease` pays 1000e18 and 2000e18 |
| `test_patched_batchReleasePaysUsers` (functionality) | PASS: two users receive 1000e18 and 2000e18, a second call pays nothing more, a stranger reverts `admin`, an empty list reverts `Empty users array` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed vesting contract. "Go to the fix" stops on the `transferFrom` that
now pays the cached releasable amount.

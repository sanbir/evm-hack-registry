# Taiko ERC20Airdrop2 — the full claim is stuck once the window closes

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/wrong-condition

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/31931-h-03-users-will-never-be-able-to-withdraw-their-claimed-aird.md -->
<!-- date: 2024-03 -->

## Key info

| | |
|---|---|
| **Protocol** | Taiko |
| **Finding** | Code4rena 2024-03 H-03, AuditVault 31931 |
| **Vulnerable code** | `ERC20Airdrop2.ongoingWithdrawals` |
| **Harm** | 100 TKO stuck in the vault. The user receives 0. |
| **Chain** | local synthetic |

## TL;DR

Tokens unlock linearly and are fully withdrawable at `claimEnd + withdrawalWindow`. `ongoingWithdrawals` reverts as soon as `block.timestamp` is greater than that instant. A user who is not in the block at that exact timestamp cannot withdraw the remainder. This block is already past the window: the user claimed 100 TKO, `withdraw` reverts with `WITHDRAWALS_NOT_ONGOING`, and the vault still holds 100 TKO. A buffer after full unlock lets the same call pay the user 100 TKO.

## The vulnerable code

```solidity
modifier ongoingWithdrawals() {
    // @> VULN: equality is the full unlock, and the next timestamp is already too late
    if (claimEnd > block.timestamp || claimEnd + withdrawalWindow < block.timestamp) {
        revert WITHDRAWALS_NOT_ONGOING();
    }
    _;
}
```

`getBalance` caps the elapsed time at `claimEnd + withdrawalWindow`, so that timestamp is a 100 percent unlock. One second later the modifier rejects the call, and the unpaid remainder stays in the vault.

## Root cause

The close of the window and the moment of full unlock are the same timestamp, and the comparison is strict. There is no time after a full unlock in which `withdraw` still succeeds.

## Preconditions

`claimEnd` is 1000 and `withdrawalWindow` is 1000, so full unlock was timestamp 2000. The block timestamp is 1000000, set once for the block. `run()` does not warp. The user has `claimedAmount` of 100 TKO and `withdrawnAmount` of 0. The vault holds the 100 TKO and has approved the airdrop.

## Attack walkthrough

1. `windowClosed` is true: 2000 is less than 1000000.
2. The vault is minted 100 TKO and the user is seeded as claimed for 100.
3. `withdraw` hits the modifier. `claimEnd + withdrawalWindow < block.timestamp`, so it reverts `WITHDRAWALS_NOT_ONGOING`.
4. The user balance stays 0. The vault still holds 100 TKO.

The control adds a buffer after `claimEnd + withdrawalWindow`. On this same block the modifier passes. `getBalance` caps at the window end and returns the full 100. The user receives 100 TKO and the vault ends at 0.

## Diagrams

```mermaid
flowchart TD
    A["User claimed 100 TKO and the vault holds it"] --> B["Block timestamp is past claimEnd plus the window"]
    B --> C["VULN: ongoingWithdrawals reverts WITHDRAWALS_NOT_ONGOING"]
    C --> D["getBalance and transferFrom never run"]
    D --> E["100 TKO stays in the vault and the user receives 0"]
```

## Impact

The unpaid claim, here the entire 100 TKO, cannot be withdrawn. The tokens remain in the vault.

## Remediation

Keep withdrawals open for a buffer after `claimEnd + withdrawalWindow`, so a user can still take the fully unlocked balance. Do not close the window on the same timestamp that first reaches 100 percent.

## Fix

**Keep withdrawals open for a 30-day grace period after full unlock.** `ongoingWithdrawals` now
closes at `claimEnd + withdrawalWindow + WITHDRAWAL_GRACE_PERIOD`, with a new constant
`WITHDRAWAL_GRACE_PERIOD = 30 days`. Nothing else changes: the constant takes no storage slot,
and `getBalance`, `withdraw` and the interface are as before. This is the fix Taiko shipped
([taiko-mono PR #16596](https://github.com/taikoxyz/taiko-mono/pull/16596)).

```diff
     mapping(address => uint256) public withdrawnAmount;
-
+    uint256 public constant WITHDRAWAL_GRACE_PERIOD = 30 days; // FIX: withdrawals stay open after full unlock
     error WITHDRAWALS_NOT_ONGOING();
 
     modifier ongoingWithdrawals() {
-        // @> VULN: equality is the full unlock, and the next timestamp is already too late
-        if (claimEnd > block.timestamp || claimEnd + withdrawalWindow < block.timestamp) {
+        // FIX: the window closes WITHDRAWAL_GRACE_PERIOD after the full unlock, not at it
+        if (claimEnd > block.timestamp || claimEnd + withdrawalWindow + WITHDRAWAL_GRACE_PERIOD < block.timestamp) {
             revert WITHDRAWALS_NOT_ONGOING();
         }
         _;
```

**Why it stops the exploit.** The claim was stuck because the modifier rejected every timestamp
after full unlock. With the fix the bound is 2000 + 2592000 = 2594000, above this block's
1000000, so `withdraw` passes the modifier, `getBalance` returns the full 100 TKO and the vault
pays it to the user. The run's check that the claim is stuck (`require(withdrawReverted)`) then
reverts with `withdraw must revert` and the run is rolled back. On the same state, the patch
test withdraws the full 100 TKO and the vault ends at 0.

**Provenance.** Taiko's fix for Code4rena 2024-03 H-03, PR #16596 (merge commit `bc542d8`),
applied verbatim to this PoC's `ERC20Airdrop2`. The warden recommended a buffer on the same
bound; Taiko chose 30 days. The constant sits on the blank line before the error declaration so
the rest of the file keeps its line numbers. Taiko later removed `ERC20Airdrop2` altogether.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/31931-h-03-users-will-never-be-able-to-withdraw-their-claimed-aird.sol](patch/src/test/31931-h-03-users-will-never-be-able-to-withdraw-their-claimed-aird.sol);
[test/31931-h-03-users-will-never-be-able-to-withdraw-their-claimed-aird_patch.sol](test/31931-h-03-users-will-never-be-able-to-withdraw-their-claimed-aird_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_full_claim_stuck_after_window` (control, original code) | PASS: `withdraw` reverts `WITHDRAWALS_NOT_ONGOING`, the user receives 0, 100 TKO stays in the vault |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdraw must revert`; on the same state the user withdraws 100 TKO and the vault ends at 0 |
| `test_patched_linearUnlockThenRemainderInGracePeriod` (functionality) | PASS: reverts before `claimEnd`; 50 TKO at mid-window; the other 50 one second after full unlock; no double payment; the window still closes one second after the grace period |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed airdrop. "Go to the fix" stops on the window check that now passes.

## How to reproduce

```bash
cd 31931-h-03-users-will-never-be-able-to-withdraw-their-claimed-aird_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/31931-h-03-users-will-never-be-able-to-withdraw-their-claimed-aird.md
- Code4rena report: https://code4rena.com/reports/2024-03-taiko
- Vulnerable modifier: https://github.com/code-423n4/2024-03-taiko/blob/f58384f44dbf4c6535264a472322322705133b11/packages/protocol/contracts/team/airdrop/ERC20Airdrop2.sol#L39

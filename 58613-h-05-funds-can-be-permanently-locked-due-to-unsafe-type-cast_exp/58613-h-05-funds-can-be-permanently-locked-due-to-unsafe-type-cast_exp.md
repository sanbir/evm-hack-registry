# Kinetiq — Funds can be permanently locked due to unsafe type casting

> **Vulnerability classes:** vuln/integer-bounds · frozen-funds · known-pattern

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58613-h-05-funds-can-be-permanently-locked-due-to-unsafe-type-cast_exp.sol](test/58613-h-05-funds-can-be-permanently-locked-due-to-unsafe-type-cast_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58613-h-05-funds-can-be-permanently-locked-due-to-unsafe-type-cast.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `severity/high` · `sector/staking` · `integer-bounds` · `frozen-funds` · `known-pattern`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — stake above `type(uint64).max` mints full kHYPE but delegates 0; HYPE locked |
| **Protocol** | Kinetiq — StakingManager / L1Write |
| **Vulnerable code** | `_distributeStake` — `uint64(amount)` into `sendTokenDelegate` |
| **Bug class** | Unsafe downcast truncates delegation amount |
| **Finding** | Pashov Audit Group · Kinetiq 2025-02-26 · #58613 · H-05 |
| **Report** | [Kinetiq-security-review_2025-02-26](https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58613-h-05-funds-can-be-permanently-locked-due-to-unsafe-type-cast.md) |
| **Status** | Audit finding. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `L1Write.sendTokenDelegate` takes `uint64 amount`.
2. StakingManager casts `uint256 → uint64` without SafeCast.
3. For `amount = type(uint64).max + 1`, the cast becomes **0**.
4. Full HYPE is accepted and full kHYPE is minted, but **0** is delegated.
5. HYPE remains on the manager with no recovery path → permanent lock.

---

## The vulnerable code

```solidity
l1Write.sendTokenDelegate(delegateTo, uint64(amount), false); // @> VULN
// FIX: SafeCast.toUint64(amount)
```

---

## Root cause

Solidity's explicit cast to a smaller unsigned type **truncates** high bits (no revert). Values `>= 2^64` wrap in the low 64 bits; `2^64` itself becomes 0. Combined with unlimited `maxStakeAmount`, a single oversized stake bricks those funds while over-minting receipt tokens.

## Preconditions

- `maxStakeAmount == 0` (unlimited) or `> type(uint64).max`
- Stake amount `> type(uint64).max` (PoC uses `max + 1`)

## Attack walkthrough

1. Stake `type(uint64).max + 1` HYPE (~18.45 ether).
2. `kHYPE.mint` for the full amount.
3. `_distributeStake` calls L1 with `uint64` **0**.
4. Manager balance still holds the full HYPE; nothing usable on L1 for that stake.

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant SM as StakingManager
    participant L1 as L1Write
    User->>SM: stake type uint64 max plus 1
    SM->>SM: mint full kHYPE
    SM->>L1: sendTokenDelegate uint64 cast
    Note over L1: amount becomes 0
    Note over SM: full HYPE locked on manager
```

## Impact

User (or protocol) HYPE can be accepted and receipt-minted while never delegated. Withdrawal paths that assume L1 holdings cannot recover the truncated amount. Large stakes under unlimited caps are permanently stuck.

## Fix

**Require the stake to fit in uint64 before casting it for the L1 delegation.** `_distributeStake`
now checks `amount <= type(uint64).max` before `uint64(amount)` is handed to
`L1Write.sendTokenDelegate`. This is the bound check Kinetiq put in front of its uint64 L1 casts
after the audit ([StakingManager, Code4rena 2025-04 snapshot](https://github.com/code-423n4/2025-04-kinetiq/blob/main/src/StakingManager.sol#L736-L741)).
One added line; no storage layout or interface change.

```diff
         address delegateTo = currentDelegation;
         require(delegateTo != address(0), "No delegation set");
         // Source: StakingManager — l1Write.sendTokenDelegate(delegateTo, uint64(amount), false);
+        require(amount <= type(uint64).max, "Amount exceeds uint64 max"); // FIX: refuse amounts the uint64 L1 delegation cannot carry (Kinetiq post-audit code)
         l1Write.sendTokenDelegate(delegateTo, uint64(amount), false); // @> VULN: unsafe uint256→uint64 cast; amount > type(uint64).max truncates (e.g. max+1 → 0)
         // FIX: l1Write.sendTokenDelegate(delegateTo, SafeCast.toUint64(amount), false);
     }
```

**Why it stops the exploit.** The attack stakes 18446744073709551616 wei (`type(uint64).max + 1`),
which `uint64(amount)` silently truncates to 0. With the fix the bound check fails first, with
`Amount exceeds uint64 max`, and the revert unwinds the whole `stake()`: no kHYPE stays minted,
`totalStaked` is unchanged, no zero delegation is sent, and the 18.45 HYPE goes back to the
caller instead of sitting on the manager. Stakes up to `type(uint64).max` are delegated in full
as before.

**Provenance.** Pashov's recommendation is OpenZeppelin `SafeCast`. The audited repository
(`kinetiq-research/lst`, fixes commit `48cfade`) is private, so the fix commit itself could not be
read. Kinetiq's later public `StakingManager` guards every uint64 L1 cast with
`require(x <= type(uint64).max, "Amount exceeds uint64 max")` (before `sendTokenDelegate` in the
deposit queue processor, in `_convertTo8Decimals`, on the spot-deposit, withdrawal and emergency
withdrawal paths). The patch adds that check verbatim before the cast in the PoC's
`_distributeStake`; it has the same effect as `SafeCast.toUint64` without importing a library.
The later code also converts amounts to 8 decimals and queues the delegation; that is a separate
change and is not part of this patch.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58613-h-05-funds-can-be-permanently-locked-due-to-unsafe-type-cast.sol](patch/src/test/58613-h-05-funds-can-be-permanently-locked-due-to-unsafe-type-cast.sol);
[test/58613-h-05-funds-can-be-permanently-locked-due-to-unsafe-type-cast_patch.sol](test/58613-h-05-funds-can-be-permanently-locked-due-to-unsafe-type-cast_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_uint64CastLocksFunds` (control, original code) | PASS: 18446744073709551616 kHYPE minted, 0 delegated, 18446744073709551616 wei stuck on the manager |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Amount exceeds uint64 max`; manager balance 0, kHYPE supply 0, `totalStaked` 0, no delegation call, caller keeps its HYPE |
| `test_patched_stakeDelegatesFullAmount` (functionality) | PASS: 1 ether and `type(uint64).max` stakes are each delegated in full to the validator, kHYPE and `totalStaked` match |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the new bound check in
`_distributeStake`, where the oversized stake is rejected before the cast.

## Sources

- [AuditVault finding #58613](https://github.com/Auditware/AuditVault/blob/main/findings/58613-h-05-funds-can-be-permanently-locked-due-to-unsafe-type-cast.md)
- [Pashov Kinetiq review 2025-02-26](https://github.com/pashov/audits/blob/master/team/md/Kinetiq-security-review_2025-02-26.md)
- Reduced source: [kinetiq-research/lst @ c83aa17](https://github.com/kinetiq-research/lst/tree/c83aa178eb429a7e084bdda402aadafe1a58dcc6) — `StakingManager` `_distributeStake` / `uint64(amount)`

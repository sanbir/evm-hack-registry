# Solady Timelock — `cancel(bytes32(0))` lets a canceller become proposer and executor

> **Vulnerability classes:** vuln/governance/timelock-bypass · vuln/access-control/broken-logic · vuln/logic/missing-validation

> **Reproduction:** self-contained Foundry PoC, no fork and no cheatcodes in the exploit. Trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45408-cancelling-bytes320-allows-timelock-takeover-spearbit-none-c.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — a canceller reinitializes the timelock as proposer and executor, then pays themselves 1000 TL with delay 0 |
| **Protocol** | Solady `Timelock` (Coinbase review) |
| **Vulnerable code** | `Timelock.cancel` slot `xor(shl(72, id), _TIMELOCK_SLOT)` |
| **Bug class** | Timelock storage collision / reinitialization |
| **Finding** | Spearbit — Solady / Coinbase, December 2024 · #45408 · Kaden |
| **Report** | [Solady-Coinbase-Spearbit-Security-Review-December-2024.pdf](https://github.com/spearbit/portfolio/blob/master/pdfs/Solady-Coinbase-Spearbit-Security-Review-December-2024.pdf) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/45408-cancelling-bytes320-allows-timelock-takeover-spearbit-none-c.md) |
| **Audited code** | `Vectorized/solady@28605fcdbefb5d0bc891db2bf08edbd9f6fa8f41` `src/accounts/Timelock.sol` |
| **Compiler** | solc 0.8.27, cancun, via_ir |

## TL;DR

`cancel` derives an operation's storage slot with `xor(shl(72, id), _TIMELOCK_SLOT)`. That slot is also where `not(minDelay)` lives. `cancel(bytes32(0))` therefore selects the delay slot. When the delay is odd, `not(delay)` has a cleared low bit, the "pending operation" check passes, and the slot is zeroed. `initialize` only refuses to run when that slot is non-zero, so the canceller initializes again, grants themselves `PROPOSER_ROLE` and `EXECUTOR_ROLE`, sets the delay to 0, and in the same block executes their own 1000 TL payout.

## The vulnerable code

```solidity
function cancel(bytes32 id) public virtual onlyRole(CANCELLER_ROLE) {
    // @> VULN: bytes32(0) selects _TIMELOCK_SLOT; this block sstores 0 over the min-delay word
    assembly {
        let s := xor(shl(72, id), _TIMELOCK_SLOT) // Operation slot.
        let p := sload(s)
        if or(and(1, p), iszero(p)) {
            // revert TimelockInvalidOperation — LSB 1, or an empty slot
        }
        sstore(s, 0) // Clears the operation's storage slot. bytes32(0) clears _TIMELOCK_SLOT.
        // FIX: s := keccak256(abi.encodePacked(id, bytes9(_TIMELOCK_SLOT)))
    }
}
```

`initialize` stores `not(initialMinDelay)` in `_TIMELOCK_SLOT` and reverts if that slot is already non-zero.

## Root cause

The operation id is not hashed into the slot. Shifting the id left by 72 bits and xoring the constant leaves the low 72 bits equal to `_TIMELOCK_SLOT` for every id, and leaves the high bits zero when the id itself is zero. The delay word is then indistinguishable from an operation. The pending check only rejects a set low bit or a zero word. `not(odd)` has a clear low bit and is non-zero, so it is wiped.

## Preconditions

The caller must already hold `CANCELLER_ROLE`. The configured min delay must be odd so `not(minDelay)` has LSB 0. No other role is required before the call. After the wipe, `initialize` is public.

## Attack walkthrough

1. Timelock is live with min delay 1001. The attacker is canceller, not proposer, not executor. Treasury holds 1000 TL (`1000000000000000000000`).
2. `cancel(bytes32(0))` zeroes `_TIMELOCK_SLOT`.
3. `initialize(0, attacker, [attacker], [attacker], [attacker])` succeeds. `minDelay()` is 0. The attacker now has `PROPOSER_ROLE` and `EXECUTOR_ROLE`.
4. They propose `treasury.pay(sink, 1000e18)` with delay 0 and execute it in the same block.
5. The sink holds 1000 TL. The treasury holds 0.

Controls, in the Foundry test only:

- Cancelling a real operation id leaves the delay slot at `not(1001)`.
- `cancel(bytes32(0))` reverts when the delay is even (1000), because `not(1000)` has LSB 1.
- The fixed hash `keccak256(id || _TIMELOCK_SLOT)` makes `cancel(0)` revert and leaves the delay at 1001. The caller does not gain a new path to `initialize`.

## Diagrams

```mermaid
flowchart TD
    A["Canceller calls cancel of bytes32 0"] --> B["Slot xor of 0 and _TIMELOCK_SLOT is the min-delay word"]
    B --> C["not of odd delay 1001 has LSB 0 so the pending check passes"]
    C --> D["VULN: sstore writes 0 and initialize is open again"]
    D --> E["Attacker initializes as proposer and executor with delay 0"]
    E --> F["Same block execute pays the attacker sink 1000 TL"]
```

## Impact

A canceller, who is not trusted to schedule or execute, becomes both proposer and executor and sets the delay to 0. They then move 1000 TL out of the timelock treasury in the same transaction. Any later operation the timelock was meant to gate can be replaced by one the attacker writes.

## Remediation

Do not derive the operation slot by shifting the caller-supplied id. Hash the id together with `_TIMELOCK_SLOT`, as in Solady PR 1231 (`keccak256(id || bytes9(_TIMELOCK_SLOT))`), so `cancel` cannot address the delay word.

## Fix

**Hash the operation id into its storage slot.** Every operation slot in the Timelock is now
`keccak256(id || bytes9(_TIMELOCK_SLOT))` instead of `xor(shl(72, id), _TIMELOCK_SLOT)`. The
change is made in the three places this reduction computes a slot (`cancel`, `propose`,
`execute`) so honest operations keep working. Storage layout, the external interface and
`initialize` are unchanged. This is the fix Solady shipped in
[PR 1231](https://github.com/Vectorized/solady/pull/1231), which Spearbit verified.

```diff
     function cancel(bytes32 id) public virtual onlyRole(CANCELLER_ROLE) {
-        // @> VULN: bytes32(0) selects _TIMELOCK_SLOT; this block sstores 0 over the min-delay word
+        // FIX (Solady PR 1231): the slot is a hash of the id, so no id can select _TIMELOCK_SLOT
         assembly {
-            let s := xor(shl(72, id), _TIMELOCK_SLOT) // Operation slot.
+            mstore(0x09, _TIMELOCK_SLOT)
+            mstore(0x00, id)
+            let s := keccak256(0x00, 0x29) // Operation slot.
             let p := sload(s)
             if or(and(1, p), iszero(p)) {
                 mstore(0x00, 0xd639b0bf) // `TimelockInvalidOperation(bytes32,uint256)`.
             ...
-            sstore(s, 0) // Clears the operation's storage slot. bytes32(0) clears _TIMELOCK_SLOT.
-            // FIX: s := keccak256(abi.encodePacked(id, bytes9(_TIMELOCK_SLOT)))
+            sstore(s, 0) // Clears the operation's storage slot.
             log2(0x00, 0x00, _CANCELLED_EVENT_SIGNATURE, id)
     ...
     function propose(address target, address to, uint256 amount, uint256 delay)
             ...
         assembly {
-            let s := xor(shl(72, id), _TIMELOCK_SLOT)
+            mstore(0x09, _TIMELOCK_SLOT)
+            mstore(0x00, id)
+            let s := keccak256(0x00, 0x29)
             if sload(s) { revert(0, 0) }
     ...
     function execute(bytes32 id) external onlyRole(EXECUTOR_ROLE) {
             ...  (both slot reads in execute)
-            let s := xor(shl(72, id), _TIMELOCK_SLOT)
+            mstore(0x09, _TIMELOCK_SLOT)
+            mstore(0x00, id)
+            let s := keccak256(0x00, 0x29)
             let p := sload(s)
```

**Why it stops the exploit.** The attack needs `cancel(bytes32(0))` to address the word that holds
`not(minDelay)`. With the hashed slot, id 0 maps to an unused slot that holds 0, so the pending
check reverts with `TimelockInvalidOperation(0, 6)` before any `sstore`. The delay word keeps
`not(1001)`, `initialize()` still reverts `TimelockAlreadyInitialized`, the attacker never gets
`PROPOSER_ROLE` or `EXECUTOR_ROLE`, and the treasury keeps all 1000 TL (the sink gets 0).

**Provenance.** Spearbit recommended that `cancel()` take the operation data and compute the id
itself. Solady kept `cancel(bytes32 id)` and changed the slot derivation instead, in `propose`,
`cancel`, `_execute`, `readyTimestamp` and `operationState`. The patch copies that derivation
verbatim. The PR's other changes (the execution `mode` in the proposal id, predecessor/salt
`opData`, the new event layout) do not concern this bug and are left out. The PoC's existing
`cancelFixed()` control function is unchanged.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45408-cancelling-bytes320-allows-timelock-takeover-spearbit-none-c.sol](patch/src/test/45408-cancelling-bytes320-allows-timelock-takeover-spearbit-none-c.sol);
[test/45408-cancelling-bytes320-allows-timelock-takeover-spearbit-none-c_patch.sol](test/45408-cancelling-bytes320-allows-timelock-takeover-spearbit-none-c_patch.sol)
runs the same `Exploit` against it.

```bash
cd 45408-cancelling-bytes320-allows-timelock-takeover-spearbit-none-c_exp && forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_canceller_becomes_proposer_and_drains` (control, original code) | PASS: sink takes 1000 TL, treasury left with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `TimelockInvalidOperation(0, 6)`; min delay stays 1001, attacker is neither proposer nor executor, sink 0 TL, treasury 1000 TL; re-`initialize` reverts |
| `test_patched_proposeCancelExecuteStillWork` (functionality) | PASS: propose, cancel a real id (delay word untouched), re-propose, execute after 1001 s pays 400 TL once; `cancel(bytes32(0))` reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Timelock. "Go to the fix" stops in `cancel`, where the zero id now
hashes to an empty slot and the call reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45408-cancelling-bytes320-allows-timelock-takeover-spearbit-none-c.md
- Spearbit report: https://github.com/spearbit/portfolio/blob/master/pdfs/Solady-Coinbase-Spearbit-Security-Review-December-2024.pdf
- Vulnerable source: https://github.com/Vectorized/solady/blob/28605fcdbefb5d0bc891db2bf08edbd9f6fa8f41/src/accounts/Timelock.sol
- Fix: https://github.com/Vectorized/solady/pull/1231 (merged 2024-12-17)

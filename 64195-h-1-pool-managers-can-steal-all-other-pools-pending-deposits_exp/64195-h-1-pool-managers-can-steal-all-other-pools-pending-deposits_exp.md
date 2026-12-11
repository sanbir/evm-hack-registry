# Centrifuge v3.1 — pool managers steal other pools pending deposits

> **Reproduction:** self-contained Foundry PoC (forge-std only) — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/64195-h-1-pool-managers-can-steal-all-other-pools-pending-deposits.md -->
<!-- date: 2025-10 -->

**AuditVault taxonomy:** lang/solidity · platform/sherlock · severity/high · genome: centralization · direct-drain · bridge-sender-auth

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — All pending deposits in globalEscrow transferable to attacker pool escrow via requestManager swap |
| **Protocol** | Centrifuge Protocol v3.1 |
| **Bug class** | Spoke.requestCallback uses current requestManager without binding to the manager that created the request |
| **Finding** | Sherlock 0x52 et al. (H-1) · #64195 |
| **Report** | https://github.com/sherlock-audit/2025-10-centrifuge-protocol-v3-1-audit-judging |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/64195-h-1-pool-managers-can-steal-all-other-pools-pending-deposits.md) |
| **Status** | Audit finding — reproduced as a standalone local synthetic |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

Spoke.requestCallback uses current requestManager without binding to the manager that created the request

**HARM:** All pending deposits in globalEscrow transferable to attacker pool escrow via requestManager swap

---

## Root cause

Spoke.requestCallback uses current requestManager without binding to the manager that created the request

## Preconditions

Protocol-specific setup as described in the original finding (roles / managers / pending state in place).

## Attack walkthrough

See the synthetic `test/64195-h-1-pool-managers-can-steal-all-other-pools-pending-deposits.sol` and the Playground story beats. The `@> VULN` marker sits on the blamed executable line.

## Diagrams

```mermaid
sequenceDiagram
    participant M as Malicious manager
    participant S as Spoke
    participant H as Hub
    participant A as AsyncRequestManager
    participant G as GlobalEscrow
    H->>S: setRequestManager malicious
    M->>S: request fraudulent deposit
    H->>S: setRequestManager Async
    H->>S: requestCallback approvedDeposits
    S->>A: callback current manager
    A->>G: authTransferTo attacker escrow
```

## Impact

All pending deposits in globalEscrow transferable to attacker pool escrow via requestManager swap

## Fix

**Keep each pool's pending deposits reserved in its own escrow instead of a shared one.**
`AsyncRequestManager.approvedDeposits` no longer transfers assets out of the shared
`globalEscrow`. A deposit goes to the pool's own escrow and is recorded as reserved for that
pool; approving it only releases that reservation and reverts with `InsufficientReserve` if the
pool has less reserved. `Spoke.requestCallback`, the `Exploit` and every other contract in the
file are unchanged; the only storage addition is a `reserved` mapping appended after
`poolEscrow`. This is the fix Centrifuge shipped
([centrifuge/protocol commit 9adc8e5](https://github.com/centrifuge/protocol/commit/9adc8e519aebe9378f502b5678c7e3815cd85db3),
"Remove GlobalEscrow", PR #36), reduced to this PoC's contracts.

```diff
 contract AsyncRequestManager is IRequestManager {
     GlobalEscrow public immutable globalEscrow;
     mapping(uint256 => address) public poolEscrow; // poolId => escrow recipient
+    mapping(uint256 => uint256) public reserved; // FIX: poolId => pending deposits held in that pool's escrow
 
@@
+    /// FIX: a deposit goes straight to the pool's own escrow and is reserved for that pool.
+    function requestDeposit(uint256 poolId, uint256 assetAmount) external {
+        address esc = poolEscrow[poolId];
+        require(esc != address(0), "no escrow");
+        require(globalEscrow.asset().transferFrom(msg.sender, esc, assetAmount), "xfer");
+        reserved[poolId] += assetAmount;
+    }
+
@@
     function approvedDeposits(uint256 poolId, uint256 assetAmount) public {
         address esc = poolEscrow[poolId];
         require(esc != address(0), "no escrow");
-        // Note deposit and transfer from global escrow into the pool escrow
-        globalEscrow.authTransferTo(esc, assetAmount);
+        // FIX: no transfer out of a shared escrow. Only release what was reserved for this pool.
+        require(reserved[poolId] >= assetAmount, "InsufficientReserve");
+        reserved[poolId] -= assetAmount;
     }
```

**Why it stops the exploit.** The attack still gets as far as before: the malicious manager's
request for 1000 USDC is accepted, the attacker swaps pool 999 to `AsyncRequestManager`, and
`requestCallback` forwards the approval to it. The theft itself needed `approvedDeposits` to
pay out of an escrow that held every pool's pending deposits. Now it can only release deposits
reserved for pool 999, which is 0, so it reverts with `InsufficientReserve` and `run()` reverts
with it: the 1000 USDC of pending deposits stay in escrow and the attacker's pool escrow receives
nothing. Swapping request managers no longer matters, because no request manager can move
another pool's deposits.

**Provenance.** Sherlock records the fix as Centrifuge's internal PR #36, which is public as
commit 9adc8e5 in `centrifuge/protocol` and is part of v3.1.0. Centrifuge did not adopt the
finding's recommendation (governance whitelists of request managers on the Spoke and Hub), and
it did not bind the callback to the requesting manager as the comment in the PoC's `Spoke`
suggests: `Spoke.requestCallback` still calls the current manager in v3.1.0. It removed the
shared escrow instead. Deposits go to the pool's `PoolEscrow` and are reserved per reserver and
reason, and `approvedDeposits` calls `balanceSheet.unreserve` on that escrow, which reverts
`InsufficientReserve`, instead of `globalEscrow.authTransferTo`. The patch models this with a
per-pool `reserved` ledger in `AsyncRequestManager` and a `requestDeposit` for the honest
deposit path. `GlobalEscrow` stays in the file but the request manager no longer moves funds
out of it, so the `Exploit` runs unmodified; its 1000 USDC seed stands for other pools' pending
deposits.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/64195-h-1-pool-managers-can-steal-all-other-pools-pending-deposits.sol](patch/src/test/64195-h-1-pool-managers-can-steal-all-other-pools-pending-deposits.sol);
[test/64195-h-1-pool-managers-can-steal-all-other-pools-pending-deposits_patch.sol](test/64195-h-1-pool-managers-can-steal-all-other-pools-pending-deposits_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: attacker pool escrow receives 1000 USDC, `globalEscrow` left with 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `InsufficientReserve`; `globalEscrow` keeps 1000 USDC, attacker pool escrow 0, nothing reserved for pool 999 |
| `test_patched_honestDepositSafeAndApprovable` (deposits still work) | PASS: an investor's 1000 USDC deposit lands in pool A's escrow and is reserved; the manager-swap attack on pool 999 reverts and leaves it untouched; pool A's own approval releases it, and approving 1 more reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed request manager. "Go to the fix" stops on the `requestCallback`
line where the call into `AsyncRequestManager` comes back reverted; "View the fix" shows the
change.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/64195-h-1-pool-managers-can-steal-all-other-pools-pending-deposits.md)
- Report: https://github.com/sherlock-audit/2025-10-centrifuge-protocol-v3-1-audit-judging
- Reduced source provenance: github.com/sherlock-audit/2025-10-centrifuge-protocol-v3-1-audit Spoke.sol requestCallback

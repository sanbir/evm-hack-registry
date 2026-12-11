# Recall — [H-06] Reentrancy in leave() leads to halting of bottom-up checkpoints

> **Vulnerability classes:** severity/high · platform/code4rena · sector/staking · sector/governance
>
> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork, no RPC.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65093-h-06-reentrancy-in-function.md -->
<!-- date: 2025-02 -->

**AuditVault taxonomy:** `lang/solidity` · `platform/code4rena` · `has/poc` · `severity/high` · protocol Recall

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Reentrancy via genesis ETH refund + unguarded stake() bootstraps mid-leave; confirmDeposit reverts forever |
| **Protocol** | [Recall](https://code4rena.com/reports/2025-02-recall) (IPC / subnet actor) |
| **Finding** | Code4rena 2025-02-recall · #65093 |
| **Report** | [2025-02-recall](https://code4rena.com/reports/2025-02-recall) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65093-h-06-reentrancy-in-function.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

Reentrancy via genesis ETH refund + unguarded stake() bootstraps mid-leave; confirmDeposit reverts forever

---

## The vulnerable code

```solidity
(bool success, ) = payable(msg.sender).call{value: genesisBal}(""); // @> VULN
```

**Fix:** CEI; nonReentrant on stake/join; re-check !bootstrapped after external calls.

---

## Root cause

See vulnerable line above. Reduced synthetic preserves the blamed statement verbatim (`@> VULN`).

---

## Preconditions

- Audited Recall / IPC contracts at contest commit `ab5f90b9`.
- Attack path as described in the Code4rena report.

---

## Attack walkthrough

1. Deploy the synthetic vulnerable surface.
2. Execute the attack in `Exploit.run()`.
3. Assert the report's concrete harm (funds / liveness / forged consensus).

---

## Diagrams

```mermaid
flowchart TD
    A["Attacker crafts inputs"] --> B["Vulnerable function executes"]
    B --> C{"Bug condition?"}
    C -- "yes" --> D["HARM: Reentrancy via genesis ETH refund + unguarded stake() bootstraps mid-leave; confirmDeposit reverts forever"]
    C -- "no" --> E["Would be safe if fixed"]
```

```mermaid
sequenceDiagram
    participant A as Attacker
    participant V as Vulnerable
    participant S as State
    A->>V: trigger
    V->>S: bad update
    Note over V: @> VULN line
    S-->>A: harm realized
```

## Remediation

CEI; nonReentrant on stake/join; re-check !bootstrapped after external calls.

---

## Fix

**Check bootstrapped again after the genesis refund in leave().** The pre-bootstrap block now
ends right after the genesis refund, and a second `if (!bootstrapped)` guards the
withdraw-with-confirm and collateral refund. If the subnet was bootstrapped during the refund,
`leave()` falls through to the existing bootstrapped path (queue the withdrawal, no immediate
refund). Nothing else changes: no new state, same interface, and `stake()` is still unguarded.
This is the fix IPC shipped ([consensus-shipyard/ipc#1339, commit 9663c32](https://github.com/consensus-shipyard/ipc/commit/9663c32af042acb426e04fe6c78f1b43d6e803fd)).

```diff
                 require(success, "xfer");
             }
-
-            // interaction must be performed after checks and changes
-            // withdrawWithConfirm — even if bootstrapped flipped during reentrancy
+        }
+        // FIX: stake() may have bootstrapped the subnet during the refund above, so check again
+        if (!bootstrapped) { // FIX: withdrawWithConfirm + refund only while still not bootstrapped
             totalConfirmedCollateral -= amount > totalConfirmedCollateral ? totalConfirmedCollateral : amount;
             collateral[msg.sender] = 0;
             (bool ok, ) = payable(msg.sender).call{value: amount}("");
             require(ok, "refund");
             return;
         }
-        // Normal bootstrapped leave: only queue withdraw, no immediate refund
+        // Bootstrapped, before this call or during the refund above: only queue withdraw, no immediate refund
         collateral[msg.sender] = 0;
     }
```

**Why it stops the exploit.** The re-entrancy itself still happens: the 1 wei genesis refund
hands control to the malicious validator, whose `stake()` of 10 ETH - 1 wei bootstraps the
subnet (50 ETH move to the gateway) and whose second `stake()` of 1 wei becomes a pending
deposit. On the original code `leave()` then refunded that 1 wei as collateral after bootstrap,
so `confirmDeposit()` found no balance and reverted with `checkpoint halt: NotEnoughBalance`.
With the fix `leave()` sees `bootstrapped == true` and only queues the withdrawal; the
SubnetActor keeps the 1 wei, `confirmDeposit()` moves it to the gateway (stake 50 ETH + 1 wei)
and nothing halts. The PoC's final `require(halted || checkpointHalted())` therefore reverts
with `checkpoint must halt`.

**Provenance.** The warden recommended the same split: refund the genesis balance in its own
`if (!s.bootstrapped)` block, then branch on `bootstrapped` again for the collateral (the
recommendation also re-reads the collateral after the refund; IPC's fix keeps the amount read at
the top). The Code4rena report records no sponsor response for H-06; the fix landed upstream
in IPC, the codebase Recall forks. Upstream `stake()` still has no reentrancy guard, so the patch
does not add one, although this write-up's Remediation lists it. The synthetic's bootstrapped
path (`collateral[msg.sender] = 0`, its stand-in for `LibStaking.withdraw`) is reused as is.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65093-h-06-reentrancy-in-function.sol](patch/src/test/65093-h-06-reentrancy-in-function.sol);
[test/65093-h-06-reentrancy-in-function_patch.sol](test/65093-h-06-reentrancy-in-function_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: subnet bootstraps mid-leave, the 1 wei is refunded after bootstrap, `confirmDeposit` reverts with `checkpoint halt: NotEnoughBalance` |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `checkpoint must halt`; replayed step by step, the subnet still bootstraps but the SubnetActor keeps the 1 wei pending deposit and `confirmDeposit` moves it to the gateway (50 ETH + 1 wei), no halt |
| `test_patched_leaveBeforeBootstrapRefunds` (functionality) | PASS: pre-bootstrap `leave()` refunds 1 ETH genesis + 10 ETH collateral |
| `test_patched_bootstrapStakeAndConfirmStillWork` (functionality) | PASS: bootstrap at 50 ETH, a 5 ETH post-bootstrap stake confirms into the gateway (55 ETH), a bootstrapped `leave()` only queues |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the second `bootstrapped` check in
`leave()`, which now sends the attacker down the queued-withdrawal path.

---

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65093-h-06-reentrancy-in-function.md)
- [Code4rena report 2025-02-recall](https://code4rena.com/reports/2025-02-recall)
- Reduced source: [code-423n4/2025-02-recall@ab5f90b9](https://github.com/code-423n4/2025-02-recall/tree/ab5f90b9b0322016ecce6dd71c528a935544bec5)

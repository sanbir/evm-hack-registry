# Kinetiq — `receive()` re-stakes Core-returned HYPE and bricks confirmWithdrawal

> **Vulnerability classes:** vuln/accounting/reward-accounting · vuln/logic/state-update · vuln/liveness/withdrawal-brick

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58555-h-03-mishandling-of-receiving-hype-in-the-stakingmanager-use_exp.sol](test/58555-h-03-mishandling-of-receiving-hype-in-the-stakingmanager-use_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58555-h-03-mishandling-of-receiving-hype-in-the-stakingmanager-use.md -->
<!-- date: 2025-04 -->

**AuditVault taxonomy:** `severity/high` · `sector/oracle` · `sector/staking` · `sector/token` · `platform/code4rena` · `reward-accounting` · `logic/state-update` · `data-corruption/accounting-error` · `known-pattern` · `always` · `redesign-logic` · `blast-radius/protocol-wide`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Core-returned HYPE is auto-staked; users cannot `confirmWithdrawal`; spurious kHYPE mint to system inflates exchange accounting |
| **Protocol** | Kinetiq — StakingManager on HyperEVM |
| **Vulnerable code** | `StakingManager.receive` — unconditionally calls `stake()` (StakingManager.sol#L208-L211) |
| **Bug class** | Native receive handler re-enters deposit path (withdrawal funds re-staked) |
| **Finding** | Code4rena 2025-04-kinetiq · #58555 · reporter **FalseGenius** |
| **Report** | [code4rena.com/reports/2025-04-kinetiq](https://code4rena.com/reports/2025-04-kinetiq) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58555-h-03-mishandling-of-receiving-hype-in-the-stakingmanager-use.md) |
| **Status** | Audit finding — acknowledged by Kinetiq. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. On HyperEVM, HYPE is the native gas token. Undelegations from Hypercore arrive as native ETH-like transfers to `StakingManager`.
2. `receive() external payable { stake(); }` immediately re-stakes any incoming HYPE and forwards it back to Core, minting kHYPE to the sender.
3. After a user queues a withdrawal, Core returns the undelegated HYPE — but it is re-staked, so the manager balance stays **0**.
4. `confirmWithdrawal` requires `address(this).balance >= pending` and reverts. The user is stuck.
5. Spurious kHYPE is minted to the system address; `totalStaked` grows again → exchange-ratio inflation. Fix: skip `stake()` when `msg.sender == systemAddress`.

---

## The vulnerable code

```solidity
receive() external payable {
    // Simply call the stake function
    stake(); // @> VULN
    // FIX: if (msg.sender != systemAddress) { stake(); }
}
```

---

## Root cause

`receive()` treats every native credit as a user deposit. Withdrawal returns and validator rewards from Core are not user deposits — they are **liquidity the manager must hold** to pay `confirmWithdrawal`. Auto-staking them empties the balance the withdrawal path needs and mints unbacked kHYPE to whoever sent the ETH (Core/system).

## Preconditions

- `targetBuffer = 0` (simplest; with buffer the user may still confirm but ratio still inflates).
- User has queued a withdrawal; operator has undelegated on L1; Core pushes HYPE back.

## Attack walkthrough

1. User stakes 1 HYPE → forwarded to Core; manager balance 0.
2. User queues full withdrawal (kHYPE burned, pending = 1e18).
3. Core `pushTo(manager, 1e18)` → `receive()` → `stake()` → HYPE re-forwarded to Core; manager balance still 0; system receives 1e18 spurious kHYPE.
4. `confirmWithdrawal` reverts (`insufficient HYPE`). User funds stuck; accounting inflated.

## Diagrams

```mermaid
sequenceDiagram
    participant User
    participant Manager as StakingManager
    participant Core as SystemCore
    User->>Manager: stake 1 HYPE
    Manager->>Core: forward 1 HYPE
    User->>Manager: queueWithdrawal
    Core->>Manager: push 1 HYPE back
    Note over Manager: receive calls stake
    Manager->>Core: re-forward 1 HYPE
    User->>Manager: confirmWithdrawal
    Manager-->>User: revert insufficient HYPE
```

## Impact

Withdrawal confirmations fail whenever Core returns HYPE through the native receive path. Users cannot exit. Spurious kHYPE mint + re-counted stake distorts the HYPE/kHYPE exchange ratio protocol-wide. The same path fires for validator rewards sent to the manager.

## Fix

**Stop receive() from staking: keep the HYPE Core sends back.** `receive()` no longer calls
`stake()`: native HYPE sent to the manager is accepted and stays there. That is the only change:
`stake()`, `queueWithdrawal`, `confirmWithdrawal`, the storage layout and the interface are as
before. This matches the `receive()` of Kinetiq's live StakingManager on HyperEVM
([implementation `0x23fda3b9…933f`](https://hyperevmscan.io/address/0x23fda3b9f944dbeaf2dcd5e7b9f8207b102c933f#code)),
which is `receive() external payable {}`.

```diff
     receive() external payable {
-        // Simply call the stake function
-        // FIX: if (msg.sender != systemAddress) { stake(); }
+        // Only accept HYPE: deposits go through stake() explicitly
+        // FIX: HYPE sent back by Core (undelegations, rewards) stays here for confirmWithdrawal
         // Storage write is receive-only (not on the direct stake() path) and
         // cannot be optimized away — locator-friendly VULN target.
-        receiveHits += 1; // @> VULN: Core-returned HYPE (and rewards) re-enter stake() — re-stakes withdrawal funds, mints kHYPE to system, manager balance stays 0 so users cannot confirmWithdrawal
-        stake();
+        receiveHits += 1; // FIX: the credit is counted and kept on the manager, never re-staked
+        // (no stake() call: Core returns are not deposits and mint no kHYPE)
     }
```

**Why it stops the exploit.** The harm starts when Core's 1 HYPE for the queued withdrawal enters
`receive()` and is re-staked: it goes straight back to Core, the system address gets 1e18 kHYPE,
`totalStaked` reaches 2e18 and the manager keeps 0, so `confirmWithdrawal` reverts. With the fix
the 1 HYPE stays on the manager. The run's check that the manager balance is 0 after Core's return
reverts with `HYPE should have been re-staked` and the whole run is rolled back. Replaying the same
steps one by one on the patched manager: the manager holds 1e18, the system address has 0 kHYPE,
`totalStaked` is 1e18, and `confirmWithdrawal` pays the user the 1 HYPE.

**Provenance.** Code4rena recommended guarding the call with
`if (msg.sender != systemAddress) { stake(); }`; the audited `StakingManager` has no
`systemAddress` variable (Core's HYPE sender is `L1_HYPE_CONTRACT`, `0x2222…2222`), and the report
records only "Kinetiq acknowledged", with no fix PR. Kinetiq's live StakingManager (proxy
`0x393D0B87Ed38fc779FD9611144aE649BA6082109`, whose `tokenAddress()` is kHYPE) points to a
`StakingManagerRouter` implementation whose `receive()` is empty: native HYPE is never auto-staked,
from Core or anyone else. The patch adopts only that `receive()` change; the rest of the redeploy
(a facet router) is not part of this fix. The PoC's receive-only `receiveHits` counter is kept so
the run stays observable.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58555-h-03-mishandling-of-receiving-hype-in-the-stakingmanager-use.sol](patch/src/test/58555-h-03-mishandling-of-receiving-hype-in-the-stakingmanager-use.sol);
[test/58555-h-03-mishandling-of-receiving-hype-in-the-stakingmanager-use_patch.sol](test/58555-h-03-mishandling-of-receiving-hype-in-the-stakingmanager-use_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_coreReturnRestakes_confirmFails` (control, original code) | PASS: manager balance 0 after Core's return, 1e18 kHYPE to the system address, `totalStaked` 2e18, `confirmWithdrawal` fails |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `HYPE should have been re-staked`; replayed step by step, the manager keeps 1e18, the system address has 0 kHYPE, `totalStaked` 1e18, the user confirms and gets 1 HYPE back |
| `test_patched_stakeWithdrawAndCoreRewardsHeld` (functionality) | PASS: two deposits mint 1:1 kHYPE; Core's 2 HYPE return plus a 0.5 HYPE reward is held without minting kHYPE; the 2 HYPE withdrawal confirms; the exchange ratio stays 1.0; a later deposit still mints and forwards |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed manager. "Go to the fix" stops in `receive()`, which now keeps Core's
HYPE instead of calling `stake()`.

## Sources

- [AuditVault finding #58555](https://github.com/Auditware/AuditVault/blob/main/findings/58555-h-03-mishandling-of-receiving-hype-in-the-stakingmanager-use.md)
- [Code4rena report 2025-04-kinetiq](https://code4rena.com/reports/2025-04-kinetiq)
- Reduced source: [code-423n4/2025-04-kinetiq @ 7f29c91](https://github.com/code-423n4/2025-04-kinetiq/blob/7f29c917c09341672e73be2f7917edf920ea2adb/src/StakingManager.sol#L208-L211) — `StakingManager.receive`

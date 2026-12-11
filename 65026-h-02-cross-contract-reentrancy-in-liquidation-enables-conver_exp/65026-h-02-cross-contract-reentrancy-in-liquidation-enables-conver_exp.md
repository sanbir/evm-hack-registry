# Panoptic — cross-contract reentrancy converts phantom shares to real shares

> **Vulnerability classes:** cross-contract · single-function · direct-drain · reentrancy-guard

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver_exp.sol](test/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver.md -->
<!-- date: 2025-12 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH — reentrant transfer of phantom shares during liquidation drains CollateralTracker** |
| **Protocol** | Panoptic |
| **Vulnerable code** | `CollateralTracker` |
| **Bug class** | cross-contract |
| **Finding** | Code4rena — Panoptic, 2025-12 · #65026 · reporter **qed** |
| **Report** | [code4rena.com/reports/2025-12-panoptic-next-core](https://code4rena.com/reports/2025-12-panoptic-next-core) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver.md) |
| **Status** | Audit finding — caught in review, not exploited on-chain. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

This is an **audit finding**, not a historical on-chain incident. The PoC keeps
the vulnerable logic **verbatim** (marked `@> VULN`) and reduces dependencies
to the minimum needed to show the claimed harm.

---

## TL;DR

1. Liquidation delegates type(uint248).max phantom shares on ct0 and ct1.
2. ct0.settleLiquidation refunds ETH to liquidator before ct1 is revoked.
3. Reentrant transferFrom moves ct1 phantom shares to the attacker.
4. revoke mints missing phantom into _internalSupply; attacker redeems real assets.

---

## The vulnerable code

See `test/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver.sol` — the `@> VULN` marker is on the blamed line (line 152 in the synthetic).

## Root cause

ETH refund reentrancy window + revoke treating transferred phantom as consumed.

## Preconditions

Protocol operating conditions that make the path reachable (see finding report). No exotic privileges beyond those the real call path requires.

## Attack walkthrough

From [output.txt](output.txt): the `Exploit.run()` path executes the attack end-to-end and `require`s the harm.

## Diagrams

```mermaid
flowchart TD
    A[Setup reduced protocol state] --> B[Trigger vulnerable path]
    B --> C[VULN line executes]
    C --> D[Harm asserted]
```

## Impact

Complete drainage of CollateralTracker assets from LPs.

## Fix

**Hold a pool-wide reentrancy lock through liquidation and refuse share transfers while it is held.**
`PanopticPool._liquidate` now takes a reentrancy lock and keeps it until both collateral trackers
have revoked the phantom shares and settled; `CollateralTracker.transfer` and `transferFrom` revert
with `Reentrancy` while that lock is held. `settleLiquidation`, `revoke`, the ETH refund and all
existing signatures are unchanged; the pool gains one appended `bool` and its public getter.

```diff
-    /// @notice transferFrom — only checks numberOfLegs == 0 (passes mid-liquidation).
+    /// @notice transferFrom — refused while the pool is mid-liquidation, then checks numberOfLegs == 0.
     function transferFrom(address from, address to, uint256 amount) public returns (bool) {
-        // @> VULN (related): no phantom-share transfer ban
-        // FIX: if (balanceOf[from] > type(uint248).max) revert PhantomSharesAreNotTransferable();
+        // FIX: the pool's legs check reverts while the pool holds its reentrancy lock
+        if (PanopticPool(poolOnly).reentrancyGuardEntered()) revert("Reentrancy");
         if (panopticPool.numberOfLegs(from) != 0) revert("PositionCountNotZero");
 
     function transfer(address to, uint256 amount) external returns (bool) {
+        if (PanopticPool(poolOnly).reentrancyGuardEntered()) revert("Reentrancy"); // FIX: same check
         if (panopticPool.numberOfLegs(msg.sender) != 0) revert("PositionCountNotZero");
 
     PanopticPoolView public viewC;
+    bool public reentrancyGuardEntered; // FIX: pool-wide lock, checked by the trackers' share transfers
 
-    function _liquidate(address liquidatee, address liquidator) external payable {
+    // FIX: liquidation holds the lock until BOTH trackers have revoked and settled
+    modifier nonReentrant() {
+        require(!reentrancyGuardEntered, "Reentrancy");
+        reentrancyGuardEntered = true;
+        _;
+        reentrancyGuardEntered = false;
+    }
+
+    function _liquidate(address liquidatee, address liquidator) external payable nonReentrant {
```

**Why it stops the exploit.** The attack needs one share transfer inside the liquidator's ETH-refund
callback: `ct0.settleLiquidation` sends the 1 wei back while ct1's 2^248-1 phantom shares are still
on the liquidatee, and `receive()` moves them with `ct1.transferFrom`. With the fix that call
reverts with `Reentrancy` before any balance moves, so the refund fails and
`require(ok, "eth")` reverts the whole liquidation. ct1's `revoke` never sees a missing phantom
balance to mint into `_internalSupply`: the vault keeps all 1000 T1, the liquidator ends with
0 shares and 0 T1, and `_internalSupply`/`totalSupply` stay at 1000e18. A liquidator that does not
re-enter still gets its refund, and transfers outside a liquidation work as before.

**Provenance.** Panoptic fixed this in commit `8d603d3` of its private repository ("Enhance
reentrancy protection and add protocol loss tracking"), listed in the
[Code4rena mitigation review](https://github.com/code-423n4/2026-02-panoptic-next-core-mitigation#mitigation-of-high--medium-severity-issues),
where the mitigation was confirmed. The released code
([panoptic-v2-core](https://github.com/panoptic-labs/panoptic-v2-core), `PanopticPool.sol` and
`CollateralTracker.sol`) adds a `TransientReentrancyGuard`: `dispatchFrom`, which runs
`_liquidate`, is `nonReentrant`; `numberOfLegs()` is `ensureNonReentrantView`; and
`CollateralTracker.transfer`/`transferFrom` call `numberOfLegs()`, so a share transfer reverts
while a liquidation is running. In this reduction `numberOfLegs` lives in a separate
`PanopticPoolView`, so the trackers read the pool's lock directly, and the lock is a storage
`bool` rather than transient storage. The per-tracker `nonReentrant` modifiers and protocol-loss
events of the same commit are left out because they do not affect this attack. Panoptic did not
adopt the report's options (a per-tracker `nonReentrant`, a phantom-share transfer ban, or moving
the refund). A per-tracker guard on its own would not stop this attack, because the callback
arrives from ct0 and re-enters ct1.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver.sol](patch/src/test/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver.sol);
[test/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver_patch.sol](test/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: the liquidator takes ct1's phantom shares and redeems the vault's 1000e18 T1 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `eth` after the reentrant `transferFrom` reverts with `Reentrancy`; vault keeps 1000e18 T1, liquidator has 0 shares and 0 T1 |
| `test_patched_honestLiquidationAndTransfersStillWork` (functionality) | PASS: an EOA liquidator gets its 1 wei refund, both phantoms are revoked, the lock is released; afterwards `transfer`/`transferFrom` and a 500e18 redeem work, and open legs still block transfers |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed contracts. "Go to the fix" stops on ct1's `transferFrom` check that
now reverts inside the refund callback.

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver.md)
- [Code4rena report](https://code4rena.com/reports/2025-12-panoptic-next-core)
- Protocol source: https://github.com/code-423n4/2025-12-panoptic

# Tapioca DAO — OFT self-call makes Magnetar msg.sender and bypasses _checkSender

> **Vulnerability classes:** missing-modifier, direct-drain, access-roles

> **Reproduction:** self-contained Foundry PoC (only `forge-std`) — no fork, no RPC.
> Full trace: [output.txt](output.txt). PoC: [test/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet_exp.sol](test/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet.md -->
<!-- date: 2024-02 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — Nested OFT self-call drains victim collateral approved to Magnetar |
| **Protocol** | Tapioca DAO |
| **Vulnerable code** | `Magnetar` (see `@>` in synthetic) |
| **Finding** | Code4rena · #32317 |
| **Report** | [https://code4rena.com/reports/2024-02-tapioca](https://code4rena.com/reports/2024-02-tapioca) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet.md) |
| **Status** | Audit finding — reproduced as a standalone local PoC |
| **Compiler** | `^0.8.24` |

---

## TL;DR

OFT self-call makes Magnetar msg.sender and bypasses _checkSender. Harm demonstrated: **Nested OFT self-call drains victim collateral approved to Magnetar**.

---

## The vulnerable code

See `test/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet.sol` — the blamed line is marked `// @> VULN`.

---

## Root cause

See the synthetic header comment and the AuditVault finding for the full root-cause write-up. The Playground preserves the vulnerable line verbatim and asserts the concrete harm in `Exploit.run()`.

## Attack walkthrough

1. Deploy the reduced vulnerable system (CREATE order: Cluster, MockERC20, Market, Magnetar).
2. Seed the preconditions from the finding (approvals, balances, whitelist).
3. Execute the attack path; the `@>` line runs.
4. `require(...)` asserts the harm.

## Diagrams

```mermaid
flowchart TD
    A["Attacker / user drives entrypoint"] --> B["Vulnerable contract path"]
    B --> C["@> VULN line executes"]
    C --> D["Harm: Nested OFT self-call drains victim collateral approved to Ma"]
```

## Impact

Nested OFT self-call drains victim collateral approved to Magnetar

## Fix

**Remove the OFT action from Magnetar.burst().** `burst()` no longer has a
`MagnetarAction.OFT` branch and `_processOFTOperation` is deleted, so an OFT action reaches a
final `revert("Magnetar_ActionNotValid")` instead of an arbitrary call to a whitelisted target.
This is the fix Tapioca shipped (commit `d4bb69d` in tapioca-periph PR 206, linked by the sponsor
in [the Code4rena issue thread](https://github.com/code-423n4/2024-02-tapioca-findings/issues/170#issuecomment-2009731108)).
The last hunk corrects the reduction: the reduced asset-module path now checks the burst caller
with `_checkSender`, as the real module does. No state variables, constructors or other functions
change; the `MagnetarAction` enum keeps its `OFT` value.

```diff
     function burst(MagnetarCall[] calldata actions) external payable {
         for (uint256 i; i < actions.length; i++) {
             MagnetarCall calldata a = actions[i];
-            if (a.id == MagnetarAction.OFT) {
-                _processOFTOperation(a);
-            } else if (a.id == MagnetarAction.AssetModule) {
+            if (a.id == MagnetarAction.AssetModule) {
                 // direct asset-module path still enforces _checkSender
                 _processAssetModule(a.call);
+            } else {
+                // FIX: the OFT action is removed; an action no branch handles reverts
+                revert("Magnetar_ActionNotValid");
             }
         }
     }

-    /// @dev OFT processor: only checks whitelist of target, NOT the selector.
-    function _processOFTOperation(MagnetarCall calldata action) internal {
-        // FIX: require allowed OFT selectors only (send/sendPacket/etc.)
-        require(cluster.isWhitelisted(0, action.target), "target not whitelisted");
-        (bool ok, ) = action.target.call{value: action.value}(action.call); // @> VULN: any calldata to whitelisted target
-        require(ok, "OFT call failed");
-    }
-

     function _processAssetModule(bytes calldata data) internal {
         (address user, address to, uint256 share) = abi.decode(data, (address, address, uint256));
+        _checkSender(user); // FIX: check the burst caller, as the real module does under delegatecall
         // Same external entry — when called via OFT self-call, msg.sender is Magnetar
         // (whitelisted), so _checkSender(user) passes for ANY user.
         this.withdrawCollateral(user, to, share);
```

**Why it stops the exploit.** The attack needs Magnetar to call its own `burst()`, so that the
nested asset-module withdraw runs with `msg.sender == Magnetar` (whitelisted) and `_checkSender`
lets it act for the victim. With the fix the attacker's outer `MagnetarAction.OFT` action has no
handler and `burst()` reverts with `Magnetar_ActionNotValid` before any call is made. `run()`
reverts with it: the victim keeps all 100 tokens of collateral and the attacker receives 0.

**Provenance.** The warden recommended checking the target function selector in
`_processOFTOperation`, and the sponsor first suggested an allow-list of selectors; the shipped
commit instead removes the OFT action entirely, and the patch follows that. In the real
`burst()` an unhandled action falls through to `revert Magnetar_ActionNotValid`; the reduced
`burst()` silently skipped unknown actions, so the patch adds that final revert. The
`_checkSender(user)` line fixes a gap in the reduction, not in Tapioca's code: the PoC's
`_processAssetModule` reaches `withdrawCollateral` through an external self-call, so its
`_checkSender` always saw Magnetar as the caller, and a plain asset-module action (no OFT wrapper)
could also withdraw any user's collateral. The real `MagnetarAssetModule` runs under delegatecall
and calls `_checkSender(data.user)` against the caller of `burst()`. That line on its own does not
stop this PoC's attack, because the nested `burst()` is called by Magnetar.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet.sol](patch/src/test/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet.sol);
[test/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet_patch.sol](test/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_oft_self_call_bypasses_checkSender_and_steals` (control, original code) | PASS: victim collateral 100 → 0, attacker receives 100 tokens |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `Magnetar_ActionNotValid`; victim keeps 100 collateral, market keeps 100 tokens, attacker 0 |
| `test_patched_assetModuleForOtherUserReverts` (no OFT wrapper) | PASS: a stranger's asset-module withdraw for the victim reverts with `Magnetar_NotAuthorized` |
| `test_patched_userWithdrawsOwnCollateral` (functionality) | PASS: the user withdraws 40 of their own 100 through `burst()`; 60 left, 40 received |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed Magnetar. "Go to the fix" stops on the `Magnetar_ActionNotValid`
revert that rejects the outer OFT action.

## Taxonomy

- missing-modifier, direct-drain, access-roles

## Sources

- [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet.md)
- [Code4rena report](https://code4rena.com/reports/2024-02-tapioca)
- Reduced from: `Tapioca-DAO/tapioca-periph Magnetar._processOFTOperation + _checkSender`

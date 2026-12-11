# Linea TokenBridge upgrade — permissionless reinitialization drains locks
<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/65618-after-the-upgrade-permissionless-attacker-can-fully-drain-th.md -->
<!-- date: 2026-03 -->
> **Vulnerability classes:** vuln/access-control/uninitialized-proxy · vuln/access-control/missing-auth
## Key info
| Field | Value |
|---|---|
| Loss | All locked ERC20 funds are transferred to attacker |
| Chain | Local synthetic |
## TL;DR
Replacing an inherited initializer changes the storage layout. The live bridge appears uninitialized, letting an arbitrary caller become admin, install an attacker message service, and execute `completeBridging` for all locked tokens.
## The vulnerable code
```solidity
initialized = true; // @> VULN: the changed inheritance layout makes this live bridge appear uninitialized after upgrade.
```
## Attack walkthrough
The PoC seeds 1000 tokens in the bridge, initializes it as attacker, installs a malicious message service, and drains all 1000 tokens through the messaging-only completion path.
## Diagrams
```mermaid
flowchart LR
    U[Unsafe upgrade] --> I[Initializer slot appears empty]
    I --> A[Attacker becomes admin]
    A --> M[Malicious message service]
    M --> D[Drain locked tokens]
```
## Remediation
Preserve `Initializable` storage across upgrades, use a safe reinitializer where needed, and validate storage layout before deployment.
## Fix

**Keep the initialization flag in the slot the live bridge already set.** Linea's fix makes
`TokenBridgeBase` inherit `Initializable` again, so `_initialized` is back in slot 0, where the
live proxy already holds the value its original initialization wrote. The upgraded bridge then
still counts as initialized. This is the fix Linea shipped ([commit 4882f33](https://github.com/Consensys/linea-monorepo/pull/2007/commits/4882f33de707085f01e54c89d090c6fba76f33a4),
PR #2007). The PoC's bridge is a fresh contract deployed by the attacker's own `Exploit`, with no
proxy and no earlier state, so the patched copy models the restored slot as the state the bridge
comes up with: `initialized = true` and `admin = LINEA_ADMIN`, a fixed stand-in for Linea's
existing admin. No storage variable is added, moved or retyped, and the external interface is
unchanged apart from the `LINEA_ADMIN` getter.

```diff
 contract TokenBridge {
     bool public initialized; address public admin; address public messageService;
-    // After the unsafe upgrade this now reads a new empty initialization slot.
+    address public constant LINEA_ADMIN = address(0x11EA); constructor() { initialized = true; admin = LINEA_ADMIN; } // FIX: TokenBridgeBase inherits Initializable again, so the flag is read from slot 0, where the live bridge's original initialization (by Linea's admin) is kept.
     function initialize(address _admin) external {
         require(!initialized, "initialized");
-        initialized = true; // @> VULN: the changed inheritance layout makes this live bridge appear uninitialized after upgrade.
+        initialized = true; // never reached on the live bridge: its preserved flag makes line 8 revert for every caller.
         admin = _admin;
     }
```

**Why it stops the exploit.** The attack depends on its first step, `initialize(attacker)`,
which works only because the upgraded bridge reads an empty initialization slot. With the
flag back in its original slot, `require(!initialized)` fails with `initialized`. The attacker
never becomes admin, so it cannot install its own message service or call `completeBridging`,
and `run()` reverts as a whole. The bridge keeps all 1000 locked tokens and its admin stays
`LINEA_ADMIN`.

**Provenance.** Cyfrin's recommendation (`TokenBridgeBase` should inherit `Initializable`) and
Linea's commit 4882f33 are the same change. Cyfrin then pointed out that slot 1, the old
reentrancy `_status` that now becomes a gap, already holds 1 on Mainnet, and Linea cleared it
with a reinitializer in [commit d99f590](https://github.com/Consensys/linea-monorepo/pull/2007/commits/d99f5906ec95102cdc67fb27039b26d15ef52a1e).
That clean-up has no counterpart in this model and is not part of the patch. The admin comes
from a constant, not from `msg.sender`, because the attacker's contract deploys the bridge in
this model and would otherwise become its admin.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/65618-after-the-upgrade-permissionless-attacker-can-fully-drain-th.sol](patch/src/test/65618-after-the-upgrade-permissionless-attacker-can-fully-drain-th.sol);
[test/65618-after-the-upgrade-permissionless-attacker-can-fully-drain-th_patch.sol](test/65618-after-the-upgrade-permissionless-attacker-can-fully-drain-th_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_reinitializeThenDrain` (control, original code) | PASS: the attacker initializes the bridge, installs its message service and drains all 1000 tokens |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `initialized`; the bridge keeps 1000 tokens, admin stays `LINEA_ADMIN`, no message service is set |
| `test_patched_adminAndMessagingStillWork` (bridge still works) | PASS: the admin sets a message service, which pays a recipient 400 tokens; strangers still cannot set the service or complete a bridging |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed bridge. "Go to the fix" stops on the `require(!initialized)` check
that now rejects the attacker's `initialize()`.

## Sources
- [AuditVault finding #65618](https://github.com/Auditware/AuditVault/blob/main/findings/65618-after-the-upgrade-permissionless-attacker-can-fully-drain-th.md)
- [Linea remediation `4882f33`](https://github.com/Consensys/linea-monorepo/pull/2007/commits/4882f33de707085f01e54c89d090c6fba76f33a4)

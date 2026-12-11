# Blackhole — inverted `setRouter` zero-address check bricks pool launches

> **Vulnerability classes:** vuln/access-control/broken-logic · vuln/logic/wrong-condition · vuln/liveness/admin-brick

> **Reproduction:** a self-contained Foundry PoC that compiles & runs in an
> isolated project with **only `forge-std`** — no fork, no RPC, no `anvil_state`.
> Full trace: [output.txt](output.txt). PoC:
> [test/58333-h-01-router-address-validation-logic-error-prevents-valid-ro_exp.sol](test/58333-h-01-router-address-validation-logic-error-prevents-valid-ro_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58333-h-01-router-address-validation-logic-error-prevents-valid-ro.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `severity/high` · `sector/dex` · `sector/governance` · `platform/code4rena` · `access-roles` · `proxy-initialization` · `logic/wrong-condition` · `data-corruption/state-manipulation` · `known-pattern` · `privileged-tx` · `add-check` · `blast-radius/single-pool`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — owner can only set the DEX router to `address(0)`, never a functional address; zero-router launches revert and lock GenesisPool liquidity |
| **Protocol** | Blackhole (Audit 507) — GenesisPoolManager |
| **Vulnerable code** | `GenesisPoolManager.setRouter` — `require(_router == address(0), "ZA")` (GenesisPoolManager.sol#L314) |
| **Bug class** | Inverted zero-address check (broken admin setter) |
| **Finding** | Code4rena 2025-05-blackhole · #58333 · reporter **AvantGard** |
| **Report** | [code4rena.com/reports/2025-05-blackhole](https://code4rena.com/reports/2025-05-blackhole) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58333-h-01-router-address-validation-logic-error-prevents-valid-ro.md) |
| **Status** | Audit finding — mitigated in Blackhole mitigation contest. Reproduced as a standalone local PoC. |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `setRouter(address _router)` is meant to let the owner update the DEX router used when a GenesisPool launches and adds liquidity.
2. The require is inverted: `require(_router == address(0), "ZA")` — so the **only** accepted value is the zero address.
3. A valid non-zero router always reverts `"ZA"`. The owner can only *clear* the router.
4. `_launchPool` passes the stored `router` into `IGenesisPool.launch`. With `router == address(0)`, launch reverts and depositors' native/funding tokens stay locked in the pool.
5. Fix: `require(_router != address(0), "ZA")`.

---

## The vulnerable code

```solidity
function setRouter(address _router) external onlyOwner {
    require(_router == address(0), "ZA"); // @> VULN: inverted check
    // FIX: require(_router != address(0), "ZA");
    router = _router;
}
```

---

## Root cause

A classic inverted null-check. The developer almost certainly meant "reject the zero address" (`!=`) but wrote "require the zero address" (`==`). The setter becomes a one-way clear function with no path to assign a working router after deploy (or after a mistaken clear).

## Preconditions

- Caller is the `owner` (privileged setter — in scope for high because core launch path depends on it).
- A GenesisPool reaches the launch stage with liquidity already deposited.

## Attack walkthrough

1. GenesisPool is funded with 1 ETH of liquidity awaiting launch.
2. Owner tries `setRouter(newValidRouter)` → reverts `"ZA"`.
3. Owner calls `setRouter(address(0))` → succeeds; `router` is cleared.
4. Owner calls `launchPool` → pool.launch reverts `"Router is address(0)"`.
5. 1 ETH remains locked; pool never launches.

## Diagrams

```mermaid
flowchart TD
    A["Owner calls setRouter(newRouter)"] --> B{"require(_router == address(0))"}
    B -->|"newRouter != 0"| C["Revert ZA"]
    B -->|"_router == 0"| D["router = address(0)"]
    D --> E["launchPool uses router"]
    E --> F["GenesisPool.launch(address(0)) reverts"]
    F --> G["Liquidity stays locked in pool"]
```

## Impact

Admin cannot repair a misconfigured or upgraded router. Clearing the router (the only successful `setRouter` path) bricks every subsequent pool launch and can permanently lock depositors' funds until a contract upgrade fixes the setter.

## Fix

**Reject the zero address in setRouter instead of requiring it.** The `require` in
`setRouter` flips from `== address(0)` to `!= address(0)`; the doc comment above it is
updated to match. Nothing else changes: same storage, same interface, same `"ZA"` message.
This is the fix Blackhole shipped: its deployed `GenesisPoolManager`
([BlackHoleDEX/Contracts](https://github.com/BlackHoleDEX/Contracts/blob/0aa8e51483c147e03bfa0cbf62c2cfed2ac85083/contracts/GenesisPoolManager.sol#L424-L427))
has `require(_router != address(0), "ZA")`.

```diff
-    /// @notice Intended: set a non-zero router. Actual: only address(0) is accepted.
+    /// @notice Sets a new non-zero router; address(0) is rejected.
     function setRouter(address _router) external onlyOwner {
-        require(_router == address(0), "ZA"); // @> VULN: inverted zero-address check — only address(0) accepted; valid routers always revert "ZA"
+        require(_router != address(0), "ZA"); // FIX: reject the zero address instead of requiring it
         // FIX: require(_router != address(0), "ZA");
         router = _router;
     }
```

**Why it stops the exploit.** The harm needs two things from the setter: a valid router must be
refused, and `address(0)` must be accepted so that `launchPool` passes a zero router to
`GenesisPool.launch`. With the fix both are reversed. In the same run, `setRouter(newValidRouter)`
succeeds, so the PoC's check that a valid router is rejected fails and `run()` reverts with
`valid router should have been rejected`. The router is never cleared, no launch is bricked, and
the 1 ETH sent to the pool is rolled back. A later `setRouter(address(0))` would revert with `"ZA"`.

**Provenance.** Code4rena's recommended mitigation is the same one-character change. Blackhole
fixed it in commit `9ee840a` of its SmartContracts repo, listed for this issue in the
[mitigation review](https://github.com/code-423n4/2025-06-blackhole-mitigation) (status:
mitigation confirmed). That repo is not public; the public deployment repo linked above contains
the fixed line. The patch applies it to the PoC's reduced `GenesisPoolManager`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58333-h-01-router-address-validation-logic-error-prevents-valid-ro.sol](patch/src/test/58333-h-01-router-address-validation-logic-error-prevents-valid-ro.sol);
[test/58333-h-01-router-address-validation-logic-error-prevents-valid-ro_patch.sol](test/58333-h-01-router-address-validation-logic-error-prevents-valid-ro_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_validRouterRejected_zeroRouterBricksLaunch` (control, original code) | PASS: valid router rejected, router cleared to `address(0)`, launch bricked, 1 ETH locked |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `valid router should have been rejected`; router still the initial one, pool holds 0 ETH, nothing bricked |
| `test_patched_ownerCanSetValidRouterAndLaunch` (functionality) | PASS: owner sets a new router, `setRouter(address(0))` reverts `ZA`, non-owner refused; a 1 ETH pool launches through the new router and releases its liquidity |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed manager. "Go to the fix" stops on the corrected check, which the new
router now passes.

## Sources

- [AuditVault finding #58333](https://github.com/Auditware/AuditVault/blob/main/findings/58333-h-01-router-address-validation-logic-error-prevents-valid-ro.md)
- [Code4rena report 2025-05-blackhole](https://code4rena.com/reports/2025-05-blackhole)
- Reduced source: [code-423n4/2025-05-blackhole @ 92fff84](https://github.com/code-423n4/2025-05-blackhole/blob/92fff849d3b266e609e6d63478c4164d9f608e91/contracts/GenesisPoolManager.sol#L314) — `GenesisPoolManager.setRouter`

# Burve SimplexDiamond — Unrestricted `diamondCut` allows unauthorized facet modifications

> **Vulnerability classes:** missing-modifier · admin-takeover · access-roles

> **Reproduction:** self-contained Foundry PoC, offline, forge-std only.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55210-c-03-unrestricted-diamondcut-allows-unauthorized-facet-modif.md -->
<!-- date: 2025-01 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — anyone can replace facets and drain protocol TVL |
| **Protocol** | Burve — SimplexDiamond (EIP-2535) |
| **Vulnerable code** | `diamondCut` with no owner/admin check |
| **Bug class** | Missing access control on diamond upgrade surface |
| **Finding** | Pashov Audit Group — Burve, Jan 2025 · #55210 · C-03 |
| **Report** | [Burve-security-review_2025-01-29](https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-01-29.md) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/55210-c-03-unrestricted-diamondcut-allows-unauthorized-facet-modif.md) |
| **Compiler** | `^0.8.24` (PoC) |

---

## TL;DR

1. `SimplexDiamond` exposes `diamondCut` without `AdminLib.validateOwner()` (or any auth).
2. Any address can add/replace/remove facet selectors.
3. Attacker adds a `drain` facet and empties the diamond's token balance.
4. **HARM:** full TVL stolen.

---

## The vulnerable code

```solidity
function diamondCut(bytes4 selector, address newFacet) external {
    // FIX: require(msg.sender == diamondOwner, "not owner");
    facets[selector] = newFacet; // @> VULN: unrestricted diamondCut
}
```

---

## Root cause

EIP-2535 upgrade entrypoint registered without an owner/admin guard.

## Preconditions

- Diamond holds TVL (or any valuable storage/balance reachable via a new facet).
- Attacker has no admin role.

## Attack walkthrough

1. Protocol bootstraps honest facets; diamond holds 100e18.
2. Attacker calls `diamondCut(drainSelector, DrainFacet)`.
3. Attacker calls `drain(token, attacker)` via the diamond fallback.
4. **HARM:** 100e18 drained.

## Diagrams

```mermaid
sequenceDiagram
    participant Attacker
    participant Diamond as SimplexDiamond
    participant Drain as DrainFacet

    Note over Diamond: TVL = 100e18
    Attacker->>Diamond: diamondCut(drainSel, DrainFacet)
    Note over Diamond: no owner check
    Attacker->>Diamond: drain(token, attacker)
    Diamond->>Drain: delegatecall
    Drain-->>Attacker: 100e18
```

## Impact

Complete loss of control of the diamond and any assets it holds.

## Sources

- [AuditVault finding #55210](https://github.com/Auditware/AuditVault/blob/main/findings/55210-c-03-unrestricted-diamondcut-allows-unauthorized-facet-modif.md)
- [Pashov Burve review 2025-01-29](https://github.com/pashov/audits/blob/master/team/md/Burve-security-review_2025-01-29.md)
- Reduced C2 synthetic from finding PoC (`test_rediamondCut`)

## Fix

**Restrict diamondCut to the protocol admin.** `diamondCut` now requires `msg.sender == CUT_ADMIN` before it writes `facets`. `CUT_ADMIN` is an internal constant, so the storage layout does not change. `setFacet` and the `diamondCut` signature stay as they are.

```diff
-/// @notice Minimal EIP-2535 diamond. diamondCut has NO access control — the vuln.
+/// @notice Minimal EIP-2535 diamond. diamondCut is restricted to CUT_ADMIN.
 contract SimplexDiamond {

-    /// @dev Blamed API — mirrors DiamondCutFacet.diamondCut with no permission check.
+    address internal constant CUT_ADMIN = 0x000000000000000000000000000000000000AD01; // AdminLib owner; not diamondOwner
+
+    /// @dev DiamondCutFacet.diamondCut, restricted to the protocol admin.
     function diamondCut(bytes4 selector, address newFacet) external {
-        // FIX: require(msg.sender == diamondOwner, "not owner"); // AdminLib.validateOwner()
+        require(msg.sender == CUT_ADMIN, "not owner"); // AdminLib.validateOwner()
         address old = facets[selector];
-        facets[selector] = newFacet; // @> VULN: unrestricted diamondCut — any caller can replace facets
+        facets[selector] = newFacet;
         emit DiamondCut(selector, old, newFacet);
     }
```

**Why it stops the exploit.** `run()` still calls `diamondCut` with the drain selector. The caller is the Exploit contract, which is `diamondOwner`, not `CUT_ADMIN`. The call reverts with `not owner` before `facets` is written. The drain selector stays empty, the diamond keeps **100e18**, and the attacker balance stays **0**.

**Provenance.** Pashov C-03 recommends `AdminLib.validateOwner()` on `diamondCut`. Burve shipped that in [Commons e3af1fa](https://github.com/itos-finance/Commons/commit/e3af1fa1cb5dcf451353d1816dec6da80ed972f2), replacing a commented `AdminLib.validateLevel(3)` with `AdminLib.validateOwner()`, which reverts `NotOwner` unless `msg.sender` is the stored admin. `SimplexDiamond` sets that owner with `AdminLib.initOwner(msg.sender)`. This reduction has no `AdminLib`. The Exploit deploys the diamond and passes `address(this)` as `diamondOwner`, then calls `diamondCut` itself, so a check against `diamondOwner` would still allow this run. `CUT_ADMIN` stands in for that stored owner. It is not a denylist of the caller.

**Verified with Foundry.** The patched copy is [patch/src/test/55210-c-03-unrestricted-diamondcut-allows-unauthorized-facet-modif.sol](patch/src/test/55210-c-03-unrestricted-diamondcut-allows-unauthorized-facet-modif.sol). [test/55210-c-03-unrestricted-diamondcut-allows-unauthorized-facet-modif_patch.sol](test/55210-c-03-unrestricted-diamondcut-allows-unauthorized-facet-modif_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit` (control, original code) | PASS: `stolen` is 100e18 and the diamond balance is 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `not owner`; the diamond keeps 100e18, the attacker balance is 0, and the drain selector stays empty |
| `test_patched_adminCutAndBootstrapStillWork` (functionality) | PASS: a non-admin `diamondCut` reverts with `not owner`; `setFacet` still installs the view; the admin's `diamondCut` replaces it and `tvl()` returns 100e18 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `CUT_ADMIN` check that reverts with `not owner`.

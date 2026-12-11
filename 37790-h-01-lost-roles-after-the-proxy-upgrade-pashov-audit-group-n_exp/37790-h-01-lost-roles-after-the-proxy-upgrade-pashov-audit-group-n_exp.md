# Gains Network: proxy upgrade moves accessControl and drops every role

> **Vulnerability classes:** `vuln/access-control/proxy-storage-collision` · `vuln/access-control/missing-auth`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/37790-h-01-lost-roles-after-the-proxy-upgrade-pashov-audit-group-n.md -->
<!-- date: 2024-02 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | No tokens move. The ROLES_MANAGER gate stops working |
| **Vulnerable contract** | `StoreV2.hasRole` (upgraded `AddressStore`) |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` (stands in for the proxy admin) |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model of the Arbitrum diamond · block 0 · 2024-02 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | Storage layout shift of a mapping across an upgrade |

## TL;DR

The live `GNSMultiCollatDiamond` keeps `accessControl` at storage slot 2. The upgrade inserts `gnsStaking` and `linkErc677` in front of that mapping, so `hasRole` hashes slot 4. The manager's role bit is still in the proxy, but every role-gated call reverts until a later upgrade puts the mapping back.

## Background

Pashov Audit Group's February 2024 Gains Network review, finding H-01. The deployed diamond on Arbitrum is `0xFF162c694eAA571f685030649814282eA457f169`. The report's test grants `Role.ROLES_MANAGER` to `0x1632C38cB208df8409753729dBfbA5c58626F637` and shows `hasRole` flipping after `upgradeTo`. This reduction uses the same slot arithmetic with a minimal EIP-1967 proxy. No funds move; the harm is that role-gated admin calls brick.

## The vulnerable code

```solidity
function hasRole(address account, uint8 role) external view returns (bool) {
    return accessControl[account][role]; // @> VULN: hasRole now hashes slot 4; the granted role is still stored at slot 2
}
```

`StoreV1` packs the initializer into slot 0, `gns` into slot 1, and the mapping into slot 2. `StoreV2` adds two addresses before the mapping, so the mapping base becomes slot 4. The recommended fix appends the new addresses after the mapping.

```diff
- address gnsStaking;
- address linkErc677;
  mapping(address => mapping(uint8 => bool)) accessControl;
+ address gnsStaking;
+ address linkErc677;
```

## Root cause

Mapping keys are hashed with the mapping's own slot. Moving the slot makes every previously written key read as empty. The upgrade does not copy the old slots.

## Preconditions

- The proxy already stores a role grant under the slot-2 layout.
- The new implementation inserts variables ahead of `accessControl`.
- A role-gated function is called after the upgrade.

## Attack walkthrough

1. The proxy is pointed at `StoreV1` and the manager is granted `ROLES_MANAGER`. `setGnsStaking` succeeds.
2. The proxy is upgraded to `StoreV2` with no storage migration.
3. `hasRole` reads slot 4 and returns false.
4. `setGnsStaking` hits the same empty mapping and reverts `LostRole`.

## Diagrams

```mermaid
flowchart TD
    A["Role bit is written in accessControl at slot 2"] --> B["Upgrade inserts two addresses before the mapping"]
    B --> C["VULN: hasRole hashes slot 4 and returns false"]
    C --> D["setGnsStaking reverts LostRole"]
    D --> E["Role-gated admin calls stay bricked"]
    B --> F["Control keeps the mapping at slot 2"]
    F --> G["Control hasRole stays true and the gated call succeeds"]
```

## Impact

The manager who could call role-gated functions before the upgrade cannot call them after it. Trading admin actions that depend on `ROLES_MANAGER` are unavailable until another upgrade restores the layout. The report states that funds are not at risk; this run shows the same thing: the role bit is stranded and the gate reverts.

## Remediation

Add `gnsStaking` and `linkErc677` after `accessControl`, which is the layout in `StoreFixed`. The control upgrade keeps `hasRole` true and `setGnsStaking` succeeds.

## Fix

**Keep accessControl in its storage slot and append the new addresses after it.** The upgraded
`StoreV2` declares `accessControl` right after `gns`, where `StoreV1` has it, and adds
`gnsStaking` and `linkErc677` after the mapping. No variable that `StoreV1` already had changes
its slot, and the interface (`hasRole`, `setGnsStaking`, the public getters) is unchanged.

```diff
     uint64 private _initialized;
     bool private _initializing;
     address public gns;
+    // FIX: accessControl keeps the storage slot StoreV1 gave it; the new addresses are appended after it.
+    mapping(address => mapping(uint8 => bool)) public accessControl;
     address public gnsStaking;
     address public linkErc677;
-    // AddressStore.accessControl moves from slot 2 to slot 4 once Addresses holds three addresses.
-    mapping(address => mapping(uint8 => bool)) public accessControl;
 
     function hasRole(address account, uint8 role) external view returns (bool) {
-        return accessControl[account][role]; // @> VULN: hasRole now hashes slot 4; the granted role is still stored at slot 2
-        // FIX: append gnsStaking and linkErc677 after accessControl so the mapping stays at slot 2
+        return accessControl[account][role]; // FIX: hashes the StoreV1 slot, where the granted roles are still stored
+        // (gnsStaking and linkErc677 sit after the mapping, so they no longer shift it)
     }
```

**Why it stops the exploit.** The harm is the role lookup after the upgrade: `hasRole` hashed the
manager's key with a different mapping slot and found nothing. With the fix the mapping has the
same slot under both implementations, so after `upgradeTo(StoreV2)` `hasRole` returns true for the
manager and `setGnsStaking` still succeeds. The run's check that the role was lost
(`require(!roleAfter)`) reverts with `role survived` and the whole run is rolled back. In this
reduction `_initialized`, `_initializing` and `gns` pack into slot 0, so the mapping is slot 1
under `StoreV1` and the patched `StoreV2` (the vulnerable `StoreV2` moved it to slot 3; the slot
2 → 4 numbers above are the live diamond's). `gnsStaking` also stays in slot 2, so the value set
before the upgrade survives it.

**Provenance.** Pashov's recommendation is to add `gnsStaking` and `linkErc677` after the
`accessControl` mapping; the report records no fix status for H-01. Gains Network's later
verified diamond facets ship the same principle
([GNSPairsStorage on Arbiscan](https://arbiscan.io/address/0xe371bc21D31380F9dC757D41eb3Ce0359988b01F#code),
`IAddressStore` `@custom:version 8`): `AddressStore` keeps the old one-slot address group as
`uint256 __deprecated`, so `accessControl` stays in its pre-upgrade slot, and the widened
`Addresses` struct comes after the mapping. In the real code the addresses are a struct that
cannot grow in place, hence the placeholder and the relocated struct. In this flat reduction `gns`
keeps its own slot, so the patch only moves the mapping ahead of the two new addresses.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/37790-h-01-lost-roles-after-the-proxy-upgrade-pashov-audit-group-n.sol](patch/src/test/37790-h-01-lost-roles-after-the-proxy-upgrade-pashov-audit-group-n.sol);
[test/37790-h-01-lost-roles-after-the-proxy-upgrade-pashov-audit-group-n_patch.sol](test/37790-h-01-lost-roles-after-the-proxy-upgrade-pashov-audit-group-n_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_upgrade_drops_role_and_bricks_gate` (control, original code) | PASS: role true before the upgrade, false after, `setGnsStaking` reverts |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `role survived`; replaying the upgrade on the exploit's contracts keeps the role and the manager sets `gnsStaking` |
| `test_patched_layoutKeepsMappingSlot` (functionality) | PASS: the role key `StoreV1` wrote under mapping slot 1 is the key `StoreV2` reads; `gnsStaking` (slot 2) survives the upgrade |
| `test_patched_roleGateStillRejectsOutsiders` (functionality) | PASS: an account without `ROLES_MANAGER` still gets `LostRole` from `setGnsStaking` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed layout. "Go to the fix" stops on `hasRole`, which now returns true for
the manager after the upgrade.

## How to reproduce

```bash
cd 37790-h-01-lost-roles-after-the-proxy-upgrade-pashov-audit-group-n_exp
forge test -vv
```

`test_exploit_upgrade_drops_role_and_bricks_gate` asserts the role is true before the upgrade and false after, and that the gated call reverts. `test_control_mapping_kept_at_slot_2` asserts the fixed layout keeps the role. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/37790-h-01-lost-roles-after-the-proxy-upgrade-pashov-audit-group-n.md
- Pashov report: https://github.com/pashov/audits/blob/master/team/md/GainsNetwork-security-review-February.md
- Audited tree: https://github.com/GainsNetwork-org/gTrade-contracts/tree/725b997cfc632361a0e01b3d996f63bc09783e3c
- Blamed struct: `IAddressStore.sol` `Addresses` / `AddressStore.accessControl`

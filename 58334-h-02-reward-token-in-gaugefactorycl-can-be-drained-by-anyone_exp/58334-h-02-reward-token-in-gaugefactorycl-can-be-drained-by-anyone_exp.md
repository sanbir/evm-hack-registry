# Blackhole — Reward token in `GaugeFactoryCL` can be drained by anyone

> **Vulnerability classes:** reward-accounting · reward-theft · missing-authorization
>
> **Reproduction:** self-contained Foundry PoC with **only `forge-std`** — no fork.
> Full trace: [output.txt](output.txt).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58334-h-02-reward-token-in-gaugefactorycl-can-be-drained-by-anyone.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — pre-funded reward inventory drained via permissionless `createGauge` |
| **Protocol** | Blackhole (Audit 507) — GaugeFactoryCL / Algebra CL gauges |
| **Vulnerable code** | `GaugeFactoryCL.createGauge` — no access control + 1e10 seed |
| **Finding** | Code4rena — 2025-05-blackhole · #58334 · [H-02] · reporter **bareli** |
| **Report** | [code4rena.com/reports/2025-05-blackhole](https://code4rena.com/reports/2025-05-blackhole) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58334-h-02-reward-token-in-gaugefactorycl-can-be-drained-by-anyone.md) |
| **Compiler** | `^0.8.24` (PoC) |

## TL;DR

1. `createGauge` is `external` with no authorization.
2. Each call seeds Algebra eternal farming with a hardcoded `1e10` of `_rewardToken` pulled from the factory.
3. Anyone can spam the call and empty a pre-funded factory balance into attacker-chosen farms.

## The vulnerable code

```solidity
function createGauge(...) external returns (address) {
    createEternalFarming(...); // @> VULN: ungated seed of 1e10 reward
    last_gauge = address(new GaugeCL(...));
    ...
}
```

## Root cause

Factory seeding was designed as an admin/voter path but shipped without access control, while still pulling real reward tokens from the factory balance.

## Diagrams

```mermaid
flowchart TD
    A[Factory pre-funded 5e10] --> B[Attacker createGauge x5]
    B --> C[createEternalFarming pulls 1e10 each]
    C --> D[Farming holds 5e10]
    D --> E[Factory balance 0]
```

## Impact

Full drain of reward tokens held by `GaugeFactoryCL` for legitimate gauge seeding; attacker-controlled farms receive the inventory.

## Fix

**Let only the GaugeManager call createGauge.** `createGauge` gets Blackhole's `onlyGaugeManager`
modifier (`require(msg.sender == gaugeManager, "N_G_M")`), and the factory gets a `gaugeManager`
variable that its owner sets with `setGaugeManager`. The new state is appended after the existing
variables; `createGauge`'s signature and the seeding logic are unchanged. This is the access control
Blackhole shipped: it is in the verified source of the deployed
[GaugeFactoryCL implementation](https://snowtrace.io/address/0x824dbc85B7609F294148b122A2cB826Ab13F0296#code).

```diff
-    /// @notice NO access control — anyone may create gauges and seed farming.
+    /// @notice FIX: only the GaugeManager may create gauges and seed farming.
     function createGauge(
 ...
-    ) external returns (address) {
-        createEternalFarming(_pool, farmingParam.algebraEternalFarming, _rewardToken, _bonusRewardToken); // @> VULN: ungated createGauge seeds 1e10 reward from factory balance into attacker-chosen farm
-        // FIX: restrict createGauge to onlyOwner / voter / authorized factory caller.
+    ) external onlyGaugeManager returns (address) {
+        createEternalFarming(_pool, farmingParam.algebraEternalFarming, _rewardToken, _bonusRewardToken); // seeds 1e10 reward from the factory balance
+        // FIX: reached only through the GaugeManager (createGauge is onlyGaugeManager).
         last_gauge = address(new GaugeCL(_rewardToken, _pool));
 ...
     function gaugeCount() external view returns (uint256) {
         return __gauges.length;
     }
+
+    // FIX (Blackhole's mitigation): new state is appended after the existing layout.
+    address public gaugeManager;
+    address public owner = msg.sender; // stands in for the real Ownable owner / GAUGE_ADMIN
+
+    modifier onlyGaugeManager() {
+        require(msg.sender == gaugeManager, "N_G_M");
+        _;
+    }
+
+    function setGaugeManager(address _gaugeManager) external {
+        require(msg.sender == owner, "ERR: GAUGE_ADMIN");
+        require(_gaugeManager != address(0), "ZA");
+        gaugeManager = _gaugeManager;
+    }
 }
```

**Why it stops the exploit.** The drain needs an outside caller to reach `createEternalFarming`,
which approves and pulls a 1e10 seed from the factory on every call. With the fix, the attacker's
first `createGauge` call fails the `onlyGaugeManager` check and reverts with `N_G_M` before any
approval or transfer. The revert unwinds `run()`: the factory keeps all 5e10 reward tokens, the
farming contract receives nothing, and no gauge is created.

**Provenance.** Code4rena recommended access control on `createGauge`. Blackhole fixed it in commit
`584ff47` of `BlackHoleDEX/SmartContracts`, listed in the
[mitigation review](https://github.com/code-423n4/2025-06-blackhole-mitigation) as mitigation
confirmed; that commit is not publicly reachable (GitHub returns 404), so the patch follows the verified source of the deployed
implementation (`0x824dbc85…` on Avalanche, the "GaugeFactoryCL (New Implementation)" in Blackhole's
docs). There, `setGaugeManager` is `onlyAllowed` (owner or `GAUGE_ADMIN` role). The PoC's reduced
factory has no `Ownable`, so a deployer-set `owner` stands in for that check. The deployed contract
also changes the seed amount and sets a community fee; those address other findings and are not
part of this patch. In this model the `Exploit` constructor is the protocol's deploy-and-prefund
step, and `run()` is the outside attacker, which never registers a GaugeManager.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58334-h-02-reward-token-in-gaugefactorycl-can-be-drained-by-anyone.sol](patch/src/test/58334-h-02-reward-token-in-gaugefactorycl-can-be-drained-by-anyone.sol);
[test/58334-h-02-reward-token-in-gaugefactorycl-can-be-drained-by-anyone_patch.sol](test/58334-h-02-reward-token-in-gaugefactorycl-can-be-drained-by-anyone_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_anyoneDrainsRewardViaCreateGauge` (control, original code) | PASS: 5 `createGauge` calls move all 5e10 reward from the factory into the farming contract |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `N_G_M`; the factory keeps 5e10, the farm gets 0, no gauge is created |
| `test_patched_gaugeManagerCanCreateGauge` (factory still works) | PASS: the owner registers the GaugeManager, which creates a gauge seeded with 1e10; a stranger is still rejected with `N_G_M` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed factory. "Go to the fix" stops on the `onlyGaugeManager` check that
rejects the attacker's first `createGauge` call.

## Sources

- AuditVault: https://github.com/Auditware/AuditVault/blob/main/findings/58334-h-02-reward-token-in-gaugefactorycl-can-be-drained-by-anyone.md
- Report: https://code4rena.com/reports/2025-05-blackhole
- Repo@commit: code-423n4/2025-05-blackhole@92fff849d3b266e609e6d63478c4164d9f608e91 `contracts/AlgebraCLVe33/GaugeFactoryCL.sol`

Taxonomy: `[[reward-theft]]` · `[[reward-accounting]]` · `severity/high` · `sector/farm`

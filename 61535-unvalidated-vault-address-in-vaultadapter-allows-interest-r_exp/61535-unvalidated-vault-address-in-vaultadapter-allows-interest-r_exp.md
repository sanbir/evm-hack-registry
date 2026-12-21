# CAP Labs: VaultAdapter.rate stores an arbitrary vault's utilization and charges 5000 instead of 100

> **Vulnerability classes:** `vuln/oracle/missing-validation` · `vuln/oracle/price-manipulation`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r.md -->
<!-- date: 2025-05 -->

**AuditVault taxonomy:** `severity/high` · `has/github` · `has/poc` · `lang/solidity` · `sector/oracle` · `sector/lending` · `platform/trailofbits` · genome: `oracle-manipulation-resistance` · `extcall-return-validation` · `oracle/price-manipulation` · `defi/price-manipulation` · `known-pattern` · `single-tx` · `add-check` · `precondition/privileged-caller` · `misassumption/external-call-is-safe` · `blast-radius/protocol-wide`

## Key info

| Field | Value |
|---|---|
| **Loss** | 5000 collateral seized from a borrower. An honest 10% utilization charges 100 on a 1000 principal |
| **Vulnerable contract** | `VaultAdapter.rate` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2025-05 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | `_vault` is not checked before its index and utilization are stored |

## TL;DR

`rate(vault, asset)` calls `currentUtilizationIndex` and `utilization` on the address it was given and writes the results into `utilizationData`. A contract that returns index 9 and utilization 5 becomes the stored slope for that asset. Accrual on a 1000 principal then charges `1000 * 5 = 5000` and transfers that much of the borrower's collateral to the caller. The same call against a vault that reports 0.1 charges 100 and leaves 5900 of the 6000 collateral in the adapter.

## Background

Trail of Bits' May 2025 review of the CAP Labs Covered Agent Protocol, Benjamin Samuels, figure 12.1, `contracts/oracle/libraries/VaultAdapter.sol` lines 26 to 49. The function is permissionless in the quoted snippet. The short-term recommendation is an allowlist or access control. The long-term recommendation is input validation on every external address the adapter trusts.

## The vulnerable code

```solidity
uint256 index = IVault(_vault).currentUtilizationIndex(_asset);
// ...
utilization = IVault(_vault).utilization(_asset);
// @> VULN: index, lastUpdate, and the slope input come from an unvalidated _vault
utilizationData[_asset].index = index;
utilizationData[_asset].lastUpdate = block.timestamp;
```

Because `lastUpdate` starts at 0, `elapsed` equals `block.timestamp`, and the branch that reads `utilization()` is the one that runs. Both return values are still attacker-controlled. The stored index is 9 either way.

## Root cause

`_vault` is an argument, not a storage slot that was set by an admin. The adapter treats its return values as the market's utilization index and writes them into the rate state other functions read.

## Preconditions

- `VaultAdapter.rate` can be called by the attacker with any vault address.
- The adapter holds 6000 of borrower collateral against a 1000 principal.
- The attacker's vault returns `currentUtilizationIndex = 9e18` and `utilization = 5e18`. An honest vault returns utilization `0.1e18`.

## Attack walkthrough

1. `rate(evil, asset)` reads index 9 and utilization 5.
2. Storage for that asset becomes index 9, lastUpdate equal to the block timestamp, and utilization multiplier 5.
3. `accrue` computes interest as `1000 * 5` and transfers 5000 collateral to the caller.
4. 1000 collateral remains. The control vault reports 0.1, charges 100, and leaves 5900.

## Diagrams

```mermaid
flowchart TD
    A["Attacker calls rate with their own vault"] --> B["Vault returns index 9 and utilization 5"]
    B --> C["VULN adapter stores both"]
    C --> D["Accrual charges 1000 times 5"]
    D --> E["5000 collateral moves to the lender"]
    A --> F["Honest vault reports utilization 0.1"]
    F --> G["The same principal is charged 100"]
```

## Impact

The caller receives 5000 collateral tokens. The fair interest at 10% utilization is 100. The borrower who posted the 6000 is left with 1000 instead of 5900. The stored index and multiplier stay corrupted for later readers of `utilizationData`.

## Remediation

Allowlist the vault, or restrict `rate` to a trusted role, before any external call. Do not write `index`, `lastUpdate`, or `utilizationMultiplier` from an unchecked return value.

## Fix

**Key utilization data by vault and asset.** `rate` stores `index`, `lastUpdate`, and the utilization multiplier under `utilizationData[vault][asset]`. `accrue` reads the vault configured for that asset. `rate(vault, asset)` and `accrue(asset, lender)` keep the same signatures. This is the fix CAP Labs shipped ([PR #100](https://github.com/cap-labs-dev/cap-contracts/pull/100)): `utilizationData` became `vault => asset => UtilizationData`. This reduction has no RateOracle, so the configured vault lives in `vaultOf[asset]`, set by the constructor deployer.

```diff
-    mapping(address => UtilData) public utilizationData;
+    mapping(address => mapping(address => UtilData)) public utilizationData;
     Coll public coll;
     uint256 public principal = 1_000 ether;
     uint256 public charged;
+    mapping(address => address) public vaultOf;
+    address private immutable _deployer;
 
     constructor(Coll _coll) {
         coll = _coll;
+        _deployer = msg.sender;
     }
 
+    function setVault(address _asset, address _vault) external {
+        require(msg.sender == _deployer, "auth");
+        vaultOf[_asset] = _vault;
+    }
+
     function rate(address _vault, address _asset) external returns (uint256 latestAnswer) {
         uint256 elapsed;
         uint256 utilization;
-        if (block.timestamp > utilizationData[_asset].lastUpdate) {
+        if (block.timestamp > utilizationData[_vault][_asset].lastUpdate) {
             uint256 index = IVault(_vault).currentUtilizationIndex(_asset);
-            elapsed = block.timestamp - utilizationData[_asset].lastUpdate;
+            elapsed = block.timestamp - utilizationData[_vault][_asset].lastUpdate;
             if (elapsed != block.timestamp) {
-                utilization = (index - utilizationData[_asset].index) / elapsed;
+                utilization = (index - utilizationData[_vault][_asset].index) / elapsed;
             } else {
                 utilization = IVault(_vault).utilization(_asset);
             }
-            utilizationData[_asset].index = index;
-            utilizationData[_asset].lastUpdate = block.timestamp;
+            utilizationData[_vault][_asset].index = index;
+            utilizationData[_vault][_asset].lastUpdate = block.timestamp;
         } else {
             utilization = IVault(_vault).utilization(_asset);
         }
-        latestAnswer = _applySlopes(_asset, utilization, elapsed);
+        latestAnswer = _applySlopes(_vault, _asset, utilization, elapsed);
     }
 
-    function _applySlopes(address asset, uint256 utilization, uint256) internal returns (uint256) {
-        utilizationData[asset].utilizationMultiplier = utilization;
+    function _applySlopes(address vault, address asset, uint256 utilization, uint256) internal returns (uint256) {
+        utilizationData[vault][asset].utilizationMultiplier = utilization;
         return utilization;
     }
 
     function accrue(address asset, address lender) external returns (uint256 interest) {
-        uint256 util = utilizationData[asset].utilizationMultiplier;
+        uint256 util = utilizationData[vaultOf[asset]][asset].utilizationMultiplier;
```

**Why it stops the exploit.** `run()` still calls `rate(evil, ASSET)` and the evil vault still returns index 9 and utilization 5. Those values are written only to `utilizationData[evil][ASSET]`. `accrue` reads `utilizationData[vaultOf[ASSET]][ASSET]`. `vaultOf` is unset, so the multiplier is 0, interest is 0, and `require(charged == 5_000 ether)` reverts with `charged`. The adapter keeps all 6000 collateral. An honest vault configured with `setVault` still quotes 0.1 and charges 100, even if `rate(evil)` is called afterwards.

**Provenance.** Trail of Bits recommended access control on `rate` or a vault allowlist. CAP Labs resolved TOB-CAP-12 in [PR #100](https://github.com/cap-labs-dev/cap-contracts/pull/100) by keying utilization data on the vault-asset pair. The live RateOracle still passes the vault from its admin-set payload into `rate`. The patch applies that nested mapping here. `vaultOf` / `setVault` stand in for that payload because this model has no oracle. The `Exploit` getter is updated from `utilizationData(asset)` to `utilizationData(evil, asset)` so the nested mapping compiles; `run()` still calls `rate(evil)` then `accrue`.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r.sol](patch/src/test/61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r.sol); [test/61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r_patch.sol](test/61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_evil_vault_charges_5000_instead_of_100` (control, original code) | PASS: evil vault charges 5000; adapter left with 1000 |
| `test_control_honest_vault_charges_100` (control, original code) | PASS: honest 0.1 utilization charges 100; adapter left with 5900 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `charged`; lender holds 0; adapter keeps 6000 |
| `test_patched_honestVaultStillCharges100` (functionality) | PASS: configured honest vault charges 100 and leaves 5900; a later `rate(evil)` does not change that slot |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed adapter. "Go to the fix" stops on the `accrue` read of the configured vault's multiplier.

## How to reproduce

```bash
cd 61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r_exp
forge test -vv
```

`test_evil_vault_charges_5000_instead_of_100` asserts a 5000 seizure and a fair value of 100. `test_control_honest_vault_charges_100` asserts the 0.1 vault charges 100. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/61535-unvalidated-vault-address-in-vaultadapter-allows-interest-r.md
- Trail of Bits report: https://github.com/trailofbits/publications/blob/master/reviews/2025-05-caplabs-coveredagentprotocol-securityreview.pdf
- Blamed lines: `contracts/oracle/libraries/VaultAdapter.sol` lines 26-49, figure 12.1 of that review

# Harmonix — writing the NAV replaces the fee-harvest timestamp

> **Vulnerability classes:** vuln/logic/state-update · vuln/logic/fee-calculation · vuln/logic/incorrect-state-transition

> **Reproduction:** a self-contained Foundry PoC that compiles and runs offline
> with only `forge-std` — no fork and no RPC. Trace: [output.txt](output.txt).
> PoC: [test/57885-c-03-nav-value-overwrites-last-fee-harvest-time-shieldify-no_exp.sol](test/57885-c-03-nav-value-overwrites-last-fee-harvest-time-shieldify-no_exp.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/57885-c-03-nav-value-overwrites-last-fee-harvest-time-shieldify-no.md -->
<!-- date: 2025-05 -->

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — the performance-fee harvest reverts, and **100** ether of fees are skipped |
| **Protocol** | Harmonix `VaultStore` / fund harvest |
| **Vulnerable code** | `LAST_HARVEST_PERFORMANCE_FEE_TIME` is `keccak256(abi.encode("NAV"))` |
| **Bug class** | The NAV write and the harvest timestamp share one slot |
| **Finding** | Shieldify — Harmonix Finance · C-03 · id 57885 |
| **Report** | [HarmonixFinance-Hyperliquid-Security-Review.md](https://github.com/shieldify-security/audits-portfolio-md/blob/main/HarmonixFinance-Hyperliquid-Security-Review.md) |
| **Source** | [AuditVault finding](https://github.com/Auditware/AuditVault/blob/main/findings/57885-c-03-nav-value-overwrites-last-fee-harvest-time-shieldify-no.md) |
| **Status** | Reproduced here as a local synthetic of the audited constants |
| **Compiler** | solc 0.8.27, cancun, via IR |

---

## TL;DR

`LAST_HARVEST_PERFORMANCE_FEE_TIME` is defined as `keccak256(abi.encode("NAV"))`, the same constant as `NAV`. `setVaultState` writes the harvest timestamp and then the NAV into that one slot. The second write wins.

The timestamp that was requested is **0**, which is already due. The NAV that replaces it is **1000000** ether, which is above `block.timestamp`. `harvestPerformanceFee` requires `block.timestamp >= lastHarvest + 1` and reverts. `feesCollected` stays **0**. The **100** ether fee token balance stays on the fund.

A distinct hash for the timestamp leaves the slot at **0** after the NAV write. The same harvest then pays the **100** ether.

## The vulnerable code

```solidity
bytes32 internal constant NAV = keccak256(abi.encode("NAV"));
// @> VULN: this is keccak256(abi.encode("NAV")), the same constant as NAV.
bytes32 internal constant LAST_HARVEST_PERFORMANCE_FEE_TIME = keccak256(abi.encode("NAV"));
```

```solidity
store[_timeKey()] = lastHarvest;
// @> VULN: the NAV key equals the harvest-time key, so this write replaces the timestamp.
store[_navKey()] = nav;
```

The audited constant is the one in `lib/VaultStore.sol` at commit `f02157ab`.

## Root cause

Two storage keys are built from the same id. Writing NAV is not a separate slot. It is an overwrite of the last harvest time, and the value written is a NAV, not a timestamp. The harvest check then treats that NAV as the last harvest and refuses to run.

## Preconditions

- The fee due is **100** ether, already minted to the fund.
- `setVaultState` is called with `lastHarvest = 0` and `nav = 1000000 ether`.
- The minimum interval is **1** second. `block.timestamp` is at least **1**, so a preserved timestamp of **0** is already due. No warp is used.

## Attack walkthrough

1. Compare the keys. They are equal.
2. `setVaultState(1000000 ether, 0)` writes **0** and then overwrites it with the NAV.
3. The slot read back is **1000000** ether, which is greater than `block.timestamp`.
4. `harvestPerformanceFee` reverts with `HARVEST_TOO_SOON`. The fee token balance is still **100** ether.

Control: the time key is `keccak256(abi.encode("LAST_HARVEST_PERFORMANCE_FEE_TIME"))`. After the same `setVaultState`, the time slot is still **0** and the NAV slot is **1000000** ether. `harvestPerformanceFee` pays **100** ether to the caller.

## Diagrams

```mermaid
flowchart TD
  A["Harvest timestamp and NAV share one hash"] --> B["setVaultState writes timestamp 0"]
  B --> C["The NAV write stores 1000000 ether in that same slot"]
  C --> D["Harvest reads the NAV as the last harvest time"]
  D --> E["The check reverts and the 100 ether fee is skipped"]
```

## Impact

The performance fee cannot be collected after a NAV update. **100** ether that was due stays on the fund, and `feesCollected` is **0**. Distinct keys preserve the timestamp and the same harvest pays the **100** ether.

## Remediation

Define `LAST_HARVEST_PERFORMANCE_FEE_TIME` as `keccak256(abi.encode("LAST_HARVEST_PERFORMANCE_FEE_TIME"))`, not as the NAV id.

## Fix

**Give the harvest-time storage key its own identifier.** `LAST_HARVEST_PERFORMANCE_FEE_TIME`
becomes `keccak256(abi.encode("LAST_HARVEST_PERFORMANCE_FEE_TIME"))` instead of the NAV id. That
one constant is the only code change (two comments are reworded); the storage layout, the
interface and `setVaultState` / `harvestPerformanceFee` are as before.

```diff
 library VaultStore {
     bytes32 internal constant NAV = keccak256(abi.encode("NAV"));
-    // @> VULN: this is keccak256(abi.encode("NAV")), the same constant as NAV.
-    bytes32 internal constant LAST_HARVEST_PERFORMANCE_FEE_TIME = keccak256(abi.encode("NAV"));
+    // FIX: the harvest time gets its own id, no longer the NAV constant.
+    bytes32 internal constant LAST_HARVEST_PERFORMANCE_FEE_TIME = keccak256(abi.encode("LAST_HARVEST_PERFORMANCE_FEE_TIME"));
     bytes32 internal constant LAST_HARVEST_FIXED = keccak256(abi.encode("LAST_HARVEST_PERFORMANCE_FEE_TIME"));
 }
```

**Why it stops the exploit.** The harm needs the harvest-time key and the NAV key to be the same
slot, so that `store[navKey] = nav` replaces the timestamp. With the fix the two keys differ. The
run's first check, `require(fund._timeKey() == fund._navKey(), "keys collide")`, reverts with
`keys collide`, and the Fund keeps its **100** ether fee balance. The same
`setVaultState(1000000 ether, 0)` on the patched Fund leaves the time slot at **0** and the NAV
slot at **1000000** ether, and `harvestPerformanceFee` pays the **100** ether.

**Provenance.** Shieldify's C-03 recommendation, adopted verbatim
([report](https://github.com/shieldify-security/audits-portfolio-md/blob/main/HarmonixFinance-Hyperliquid-Security-Review.md)).
Harmonix answered "Fixed" and the report names a fixes-review commit (`9fd411cb`) in
`harmonixfi/core-contracts`, but that repository is not public, so the shipped change could not
be read. In this synthetic the PoC's Fund is built with `distinctKey = false`, so it still reads
the `LAST_HARVEST_PERFORMANCE_FEE_TIME` constant; the patched constant now equals the control's
`LAST_HARVEST_FIXED`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/57885-c-03-nav-value-overwrites-last-fee-harvest-time-shieldify-no.sol](patch/src/test/57885-c-03-nav-value-overwrites-last-fee-harvest-time-shieldify-no.sol);
[test/57885-c-03-nav-value-overwrites-last-fee-harvest-time-shieldify-no_patch.sol](test/57885-c-03-nav-value-overwrites-last-fee-harvest-time-shieldify-no_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_nav_write_skips_the_100_ether_fee` (control, original code) | PASS: the time slot holds 1000000 ether, the harvest reverts, 100 ether skipped, `feesCollected` 0 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `keys collide`; after `setVaultState(1000000 ether, 0)` the timestamp is 0 and the harvest pays 100 ether |
| `test_patched_navAndHarvestTimeStoredSeparately` (functionality) | PASS: NAV and harvest time kept apart; a harvest at the stored time reverts with `HARVEST_TOO_SOON`, one interval later it pays |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed store. "Go to the fix" stops on the harvest-time constant, now its own
hash.

## Sources

- [AuditVault finding 57885](https://github.com/Auditware/AuditVault/blob/main/findings/57885-c-03-nav-value-overwrites-last-fee-harvest-time-shieldify-no.md)
- [Shieldify Harmonix review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/HarmonixFinance-Hyperliquid-Security-Review.md)
- [harmonixfi/core-contracts@f02157ab VaultStore.sol](https://github.com/harmonixfi/core-contracts/blob/f02157aba919dcdd4a1133669361224108c5caef/contracts/lib/VaultStore.sol)

### Taxonomy

- `severity/high`
- `vuln/logic/state-update` · `vuln/logic/fee-calculation` · `vuln/logic/incorrect-state-transition`

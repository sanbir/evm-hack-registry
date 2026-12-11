# Cod3x LendingPoolConfigurator — updateAToken stores the wrong reserve index

> **Vulnerability classes:** vuln/data/wrong-encoding · vuln/logic/state-update

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49177-in-updateatoken-and-updatevariabledebttoken-of-the-lendingpo.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Protocol** | Cod3x LendingPoolConfigurator |
| **Finding** | Spearbit, Saw-mon and Natalie, AuditVault 49177 |
| **Vulnerable code** | `updateAToken` `abi.encodeWithSelector` |
| **Harm** | Reported balance is 0. The deposit on reserve 1 is 1000e18. Off by 1000e18. |
| **Chain** | local synthetic |

## TL;DR

`updateAToken` builds the aToken `initialize` payload without `reserveType` after `decimals`. The aToken reads word 4 of that payload as its reserve index. Word 4 is the ABI offset of the name string, 224, not reserve type 1. `balanceOf` then returns the balance at index 224, which is 0. The user deposited 1000e18 at reserve 1. The fixed encoder inserts `reserveType = 1`, and that token's `balanceOf` returns 1000e18.

## The vulnerable code

```solidity
bytes memory encodedCall = abi.encodeWithSelector(
    IInitializableAToken.initialize.selector,
    cachedPool,
    input.asset,
    input.incentivesController,
    input.decimals, // reserveType is missing after this word
    input.name,
    input.symbol,
    input.params
);

// @> VULN: word 4 is the next argument, not reserveType, because the encoder skipped it
assembly {
    w := calldataload(add(data.offset, add(4, mul(i, 32))))
}
```

`initialize` is supposed to take `reserveType` between `decimals` and `name`. The word the callee stores is 224.

## Root cause

`abi.encodeWithSelector` was not updated when `reserveType` was added to the initializer. Every argument after `decimals` shifts by one word. The aToken's reserve index becomes the name offset instead of the reserve the deposit was recorded on.

## Preconditions

The user has a balance on reserve type 1. An admin calls `updateAToken` with the short encoding. No other reserve is required for the misread: index 224 is simply empty.

## Attack walkthrough

1. Reserve 1 holds 1000e18 for the depositor. Reserve 224 holds 0.
2. `updateAToken` encodes pool, asset, incentives, decimals, name, symbol, params.
3. The aToken loads word 4 and stores 224.
4. `balanceOf` is 0. Fair balance is 1000e18. The difference is 1000e18.
5. The fixed encoding stores 1, and `balanceOf` returns 1000e18.

## Diagrams

```mermaid
flowchart TD
    A["Deposit 1000e18 on reserve 1"] --> B["updateAToken omits reserveType"]
    B --> C["VULN: word 4 is 224 and is stored as the index"]
    C --> D["balanceOf reads 0"]
    D --> E["Fixed encoding stores 1 and reads 1000e18"]
```

## Impact

After the update, the aToken reports a balance that is off by the user's entire deposit, 1000e18. Later pool calls that key on the stored reserve type read or update the wrong reserve. The control token, given the missing word, still reports 1000e18.

## Remediation

Pass `reserveType` after `decimals` in both `updateAToken` and `updateVariableDebtToken`. Prefer `abi.encodeCall` so a missing argument does not compile.

## Fix

**Pass reserveType after decimals in updateAToken, encoded with abi.encodeCall.** `updateAToken`
builds the aToken `initialize` payload with `abi.encodeCall`, which checks every argument against
`IInitializableAToken.initialize`, and passes `input.reserveType` after `decimals`. This is the fix
Cod3x shipped ([commit 8bc4648c](https://github.com/Astera-Finance/astera/commit/8bc4648c656d8088d5bf504d5a785358a8a11bb7)).
The real `UpdateATokenInput` already carries `reserveType` right after `asset`; the PoC's reduced
struct had dropped it, so the patch restores that field and the run's input sets it to 1, the
reserve the deposit is on. `AToken`, the storage layout and `updateATokenFixed` are unchanged.

```diff
     struct UpdateATokenInput {
         address asset;
+        uint256 reserveType; // FIX: the update input names the reserve (as the real UpdateATokenInput does)
         address incentivesController;
         uint8 decimals;
         string name;
 
     function updateAToken(UpdateATokenInput memory input) external returns (uint256 applied) {
-        bytes memory encodedCall = abi.encodeWithSelector(
-            IInitializableAToken.initialize.selector,
-            cachedPool,
-            input.asset,
-            input.incentivesController,
-            input.decimals,
-            input.name,
-            input.symbol,
-            input.params
+        // FIX: abi.encodeCall type-checks the arguments against initialize, and reserveType is passed after decimals
+        bytes memory encodedCall = abi.encodeCall(
+            IInitializableAToken.initialize,
+            (
+                cachedPool,
+                input.asset,
+                input.incentivesController,
+                input.decimals,
+                input.reserveType,
+                input.name,
+                input.symbol,
+                input.params
+            )
         );
         applied = aToken.applyUpdate(encodedCall);
     }
 
     function run() external {
         LendingPoolConfigurator.UpdateATokenInput memory input = LendingPoolConfigurator.UpdateATokenInput({
             asset: address(0xA11CE),
+            reserveType: 1, // the reserve the deposit is on: the patched input struct requires it
             incentivesController: address(0xB0B),
```

**Why it stops the exploit.** The harm comes from word 4 of the payload: with `reserveType` missing
it is 224, the offset of the name string, and the aToken then reads reserve 224, where the
depositor has 0 of their 1000e18. With the fix word 4 is the reserve type, 1. The aToken stores
index 1 and `balanceOf` returns the full 1000e18. The run's check that the index was shifted
(`require(storedIndex == 224)`) reverts with `shifted index` and the run is rolled back. Replaying
the same update through the patched configurator stores index 1 and reads 1000e18.

**Provenance.** Spearbit (Saw-mon and Natalie) recommended adding the missing `reserveType` and
using `abi.encodeCall`. Cod3x did both in commit 8bc4648c, in `updateAToken` and
`updateVariableDebtToken`, and Spearbit verified the fix. The PoC models only `updateAToken`, so
only that function changes here. The `reserveType` field in the run's input is the one change
outside the configurator: the patched struct requires it, and the real update input always set it.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49177-in-updateatoken-and-updatevariabledebttoken-of-the-lendingpo.sol](patch/src/test/49177-in-updateatoken-and-updatevariabledebttoken-of-the-lendingpo.sol);
[test/49177-in-updateatoken-and-updatevariabledebttoken-of-the-lendingpo_patch.sol](test/49177-in-updateatoken-and-updatevariabledebttoken-of-the-lendingpo_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_wrong_reserve_index_balance` (control, original code) | PASS: stored index 224, reported 0, fair 1000e18, off by 1000e18 |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `shifted index`; the same update then stores index 1 and `balanceOf` reads 1000e18 |
| `test_patched_updateATokenTracksTheNamedReserve` (functionality) | PASS: updates to reserves 2, 1 and 0 read 250e18, 1000e18 and 0; each stores the same index as the PoC's reference encoder |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same run against the fixed configurator. "Go to the fix" stops on the `reserveType` argument that
now fills word 4 of the payload.

## How to reproduce

```bash
cd 49177-in-updateatoken-and-updatevariabledebttoken-of-the-lendingpo_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49177-in-updateatoken-and-updatevariabledebttoken-of-the-lendingpo.md
- Spearbit report: https://github.com/spearbit/portfolio/blob/master/pdfs/Cod3x-Spearbit-Security-Review-December-2024.pdf
- The finding says the encoding was fixed in commit `8bc4648c`.

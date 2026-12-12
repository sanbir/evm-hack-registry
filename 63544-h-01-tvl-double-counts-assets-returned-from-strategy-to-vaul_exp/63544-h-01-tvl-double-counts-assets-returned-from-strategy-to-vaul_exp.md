# Elytra: receiveFromStrategy increments the vault's claimableAssets without decrementing the deposi

> **Vulnerability classes:** vuln/unfair-mint · vuln/price
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/63544-h-01-tvl-double-counts-assets-returned-from-strategy-to-vaul.md -->

## Root cause

receiveFromStrategy increments the vault's claimableAssets without decrementing the deposit pool's assetsAllocatedToStrategies, so getTotalAssetTVL double-counts the returned assets: it reports 200e18 TVL while the protocol truly holds only 100e18 (a 100e18 phantom over-report that inflates the elyAsset mint/redeem price).

```solidity
    /// @param asset Asset address
    /// @param amount Amount received
    function receiveFromStrategy(address asset, uint256 amount) external onlyStrategy {
        claimableAssets[asset] += amount; // @> increments vault claimable but never decrements ElytraDepositPoolV1.assetsAllocatedToStrategies -> TVL double-count
        emit AssetsReceivedFromStrategy(asset, amount);
    }
```

## Why it's exploitable here

receiveFromStrategy increments the vault's claimableAssets without decrementing the deposit pool's assetsAllocatedToStrategies, so getTotalAssetTVL double-counts the returned assets: it reports 200e18 TVL while the protocol truly holds only 100e18 (a 100e18 phantom over-report that inflates the elyAsset mint/redeem price).

## Attack path

```mermaid
flowchart TD
  S0["Strategy returns assets to vault"]
  S1["Credits vault, never debits pool"]
  S2["Function ends without debit"]
  S3["View exposes inflated claimable"]
  S4["Blank line between functions"]
  H["receiveFromStrategy increments the vault's claimableAssets without dec"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xbd4fd5a3ce…`:

1. **L107** — Strategy returns assets to vault: Entry: `receiveFromStrategy` is called by the strategy to hand returned assets back to the vault.
2. **L108** — Credits vault, never debits pool: Root cause: adds to `claimableAssets` but never decrements the pool's `assetsAllocatedToStrategies`, so TVL counts the assets twice.
3. **L110** — Function ends without debit: The function closes here — notably with no `decreaseStrategyAllocation` call to offset the credit just made.
4. **L113** — View exposes inflated claimable: Setup: `getClaimableAssets` returns the credited total, now overstated by the un-offset returned amount.
5. **L119** — Blank line between functions: Setup: whitespace separating the vault's accounting functions; no logic executes here.
6. **L120** — Blank line, no behavior: Setup: whitespace between functions; no behavior on this line.
7. **L125** — The missing decrement call: Setup: `decreaseStrategyAllocation` is the pool function that should have been called to cancel the double-count.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 63544-h-01-tvl-double-counts-assets-returned-from-strategy-to-vaul_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **receiveFromStrategy increments the vault's claimableAssets without decrementing the deposit pool's assetsAllocatedToStrategies, so getTotalA**. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Settle the pool's strategy allocation when a strategy returns assets to the vault.**
`receiveFromStrategy` still credits `claimableAssets`, and now also calls the deposit pool's existing
`decreaseStrategyAllocation(asset, amount)`, so returned tokens move out of
`assetsAllocatedToStrategies` instead of sitting in both buckets. The vault needs to know the pool to
make that call, so it gets one appended `depositPool` slot and a setter (the same pair the file's own
`ElytraUnstakingVaultV1Fixed` control uses), and the Exploit's buggy scenario gets the one wiring
line that its fixed scenario already has. The existing storage, the vault's other functions, the
deployment order and the attack calls do not change.

```diff
     function receiveFromStrategy(address asset, uint256 amount) external onlyStrategy {
-        claimableAssets[asset] += amount; // @> increments vault claimable but never decrements ElytraDepositPoolV1.assetsAllocatedToStrategies -> TVL double-count
+        claimableAssets[asset] += amount;
+        IElytraDepositPoolDecrement(depositPool).decreaseStrategyAllocation(asset, amount); // FIX: settle the pool's strategy allocation, no double count
         emit AssetsReceivedFromStrategy(asset, amount);
     }
 
@@
     function getClaimableAssets(address asset) external view returns (uint256) {
         return claimableAssets[asset];
     }
+
+    // FIX: the vault must know the deposit pool to settle its allocation (appended after the existing storage).
+    address public depositPool;
+
+    function setDepositPool(address _pool) external {
+        depositPool = _pool;
+    }
 }
@@
         configB.setContract(ElytraConstants.ELYTRA_UNSTAKING_VAULT, address(vaultB));
         vaultB.setStrategy(address(stratB));
+        vaultB.setDepositPool(address(poolB)); // deployment wiring the fixed vault needs
```

**Why it stops the exploit.** The pool allocates its 100e18 to the strategy
(`assetsAllocatedToStrategies` = 100e18) and the strategy hands all of it back through
`receiveFromStrategy`. On the original code the allocation stays at 100e18 while the vault's
claimable is also 100e18, so `getTotalAssetTVL` reports 200e18 against 100e18 of real tokens. With
the fix the same call lowers the allocation to 0, so TVL is 0 (pool) + 0 (allocated) + 100e18
(vault) = 100e18, equal to the real holdings. The PoC's `run()` then fails its own harm check and
reverts with `buggy TVL not double-counted`: no 100e18 phantom TVL is recorded at the sink.
`decreaseStrategyAllocation` stays callable only by the configured unstaking vault.

**Provenance.** Pashov Audit Group's recommendation for H-01 in the
[Elytra security review](https://github.com/pashov/audits/blob/master/team/md/Elytra-security-review_2025-07-10.md)
(marked Resolved): decrease the pool's `assetsAllocatedToStrategies` and `assetStrategyAllocations`
when `receiveFromStrategy` is triggered. The fixes-review commit (`0722d6f`) is in the
ElytraProtocol/contracts repository, which is not public, so the shipped code could not be checked.
The PoC's pool has no per-strategy `assetStrategyAllocations` map, so only
`assetsAllocatedToStrategies` is settled.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/63544-h-01-tvl-double-counts-assets-returned-from-strategy-to-vaul.sol](patch/src/test/63544-h-01-tvl-double-counts-assets-returned-from-strategy-to-vaul.sol);
[test/63544-h-01-tvl-double-counts-assets-returned-from-strategy-to-vaul_patch.sol](test/63544-h-01-tvl-double-counts-assets-returned-from-strategy-to-vaul_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_tvlDoubleCountsStrategyReturn` (control, original code) | PASS: TVL 200e18 against 100e18 real holdings, 100e18 phantom marked at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `buggy TVL not double-counted`; replayed step by step, TVL = real holdings = 100e18, allocation 0, vault claimable 100e18 |
| `test_patched_partialReturnKeepsTVLExact` (functionality) | PASS: of 100e18 allocated, a 40e18 return leaves 60e18 allocated and 40e18 claimable, TVL stays 150e18; only the strategy can report returns and only the vault can settle allocations |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the `decreaseStrategyAllocation` call
that settles the 100e18 allocation.

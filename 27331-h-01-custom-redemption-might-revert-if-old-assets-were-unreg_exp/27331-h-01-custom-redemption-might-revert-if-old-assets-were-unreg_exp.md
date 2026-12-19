# Reserve `quoteCustomRedemption` reverts once an old basket asset is unregistered (redemption DoS)

> **Vulnerability classes:** vuln/logic/array-out-of-bounds · vuln/defi/denial-of-service
>
> **Reproduction:** the test deploys the REAL `AssetRegistryP1` and the REAL (vulnerable) `BasketHandlerP1` at the audited commit and drives them through the real governance path. It shows the same legitimate custom-redemption request going from *working* to *reverting index-out-of-bounds* purely because governance unregistered one asset of a historical basket.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/27331-h-01-custom-redemption-might-revert-if-old-assets-were-unreg.md -->

## Root cause

Reserve's [`BasketHandlerP1.quoteCustomRedemption`](src/reserve/target/p1/BasketHandler.sol#L384-L457) prices a redemption against one or more *historical* baskets. It allocates its working array from the **current** registry size:

```solidity
IERC20[] memory erc20sAll = new IERC20[](assetRegistry.size());   // L391 - root cause
...
for (uint256 j = 0; j < b.erc20s.length; ++j) {                    // iterates the HISTORICAL basket
    ...
    erc20sAll[len] = erc20;                                        // L418 - out-of-bounds write
    ++len;
}
```

The historical basket (`basketHistory[nonce]`) can contain **more** distinct ERC20s than `assetRegistry.size()` returns, because an asset that was in an old basket can later be unregistered. When `len` reaches `assetRegistry.size()`, the next `erc20sAll[len] = erc20` writes past the end of the array and the transaction reverts with `Panic(0x32)` (array index out-of-bounds).

Redemption is a core protocol guarantee that must remain available at all times (even while frozen). Bricking it can cause a depeg, or let a malicious governance trap collateral by unregistering an asset that lives in a still-redeemable historical basket. The fix ([PR #857](https://github.com/reserve-protocol/protocol/pull/857)) reworks `redeemCustom` so the array is no longer under-sized.

## Exploit walkthrough (real numbers)

The test deploys the real components behind ERC1967 proxies (the audited `ComponentP1` constructor locks the implementation initializer, so proxies are mandatory) and wires them through a minimal `Main` (Main is pure infrastructure - component registry + `OWNER` gating - and is not part of the bug). The `BasketHandlerP1`<->`BasketLibP1` external-library link is honoured; `safeMulDivFloor` delegates its fixed-point math to the real `FixLib.mulDiv` on the backing manager.

1. Register three collateral (USDC, USDT, DAI) in the **real** `AssetRegistryP1` -> `size() == 3`.
2. Governance sets the prime basket `{0.9 USDC, 0.05 USDT, 0.05 DAI}` and calls `refreshBasket()`; the real `_switchBasket()`/`BasketLibP1.nextBasket` records **basket nonce 1 = {USDC, USDT, DAI}**.
3. `quoteCustomRedemption([nonce 1], [1e18], 1e18)` **succeeds** and returns the 3 backing assets.
4. Governance switches the prime basket to `{0.9 DAI, 0.1 USDC}` (nonce 2) and **unregisters USDT**. The real `AssetRegistry._erc20s` (an `EnumerableSet`) shrinks: `size() == 2`.
5. The identical `quoteCustomRedemption([nonce 1], [1e18], 1e18)` now **reverts `Panic(0x32)`**: `erc20sAll` is sized 2, but the 3-asset historical basket writes index 2.

The assertion proves the concrete harm: the same redemption request that returned 3 assets in step 3 reverts index-out-of-bounds in step 5 - redemption of that basket is permanently unusable.

```mermaid
sequenceDiagram
    participant Gov as Governance OWNER
    participant AR as AssetRegistryP1 real
    participant BH as BasketHandlerP1 real
    Gov->>AR: register USDC, USDT, DAI, size = 3
    Gov->>BH: setPrimeBasket + refreshBasket
    BH-->>BH: basketHistory nonce 1 = USDC, USDT, DAI
    Gov->>BH: quoteCustomRedemption nonce 1 -> OK, 3 assets
    Gov->>BH: setPrimeBasket 2-asset + refreshBasket, nonce 2
    Gov->>AR: unregister USDT, size = 2
    Gov->>BH: quoteCustomRedemption nonce 1
    BH-->>BH: erc20sAll sized 2, writes index 2
    BH-->>Gov: revert Panic 0x32 - redemption bricked
```

## Fix

**Skip unregistered collateral when quoting a custom redemption.** `quoteCustomRedemption` calls `assetRegistry.toAsset` before it appends an ERC20, and it skips a token that is unregistered or not collateral. The collateral is cached in `collsAll` and reused for the quantity math. `len` therefore stays within `assetRegistry.size()`. Storage layout and the external interface are unchanged. This is the fix Reserve shipped in [PR #857](https://github.com/reserve-protocol/protocol/pull/857) (3.0.0).

```diff
         IERC20[] memory erc20sAll = new IERC20[](assetRegistry.size());
+        ICollateral[] memory collsAll = new ICollateral[](erc20sAll.length);
         uint192[] memory refAmtsAll = new uint192[](erc20sAll.length);
```

```diff
                 uint192 amt = portions[i].mul(b.refAmts[erc20], FLOOR);
                 if (erc20Index == type(uint256).max) {
-                    erc20sAll[len] = erc20;
-
-                    // {ref} = {1} * {ref}
-                    refAmtsAll[len] = amt;
-                    ++len;
+                    // Only registered collateral is appended, so len cannot pass assetRegistry.size().
+                    try assetRegistry.toAsset(erc20) returns (IAsset asset) {
+                        if (!asset.isCollateral()) continue; // skip token if not collateral
+
+                        erc20sAll[len] = erc20;
+                        collsAll[len] = ICollateral(address(asset));
+
+                        // {ref} = {1} * {ref}
+                        refAmtsAll[len] = amt;
+                        ++len;
+                    } catch (bytes memory errData) {
+                        // untested:
+                        //     OOG pattern tested in other contracts, cost to test here is high
+                        // see: docs/solidity-style.md#Catching-Empty-Data
+                        if (errData.length == 0) revert(); // solhint-disable-line reason-string
+                        // skip token if no longer registered or other non-gas issue
+                    }
                 } else {
```

```diff
             erc20s[i] = address(erc20sAll[i]);
-
-            try assetRegistry.toAsset(IERC20(erc20s[i])) returns (IAsset asset) {
-                if (!asset.isCollateral()) continue; // skip token if no longer registered
-
-                // {tok} = {BU} * {ref/BU} / {ref/tok}
-                quantities[i] = safeMulDivFloor(
-                    amount,
-                    refAmtsAll[i],
-                    ICollateral(address(asset)).refPerTok()
-                ).shiftl_toUint(int8(asset.erc20Decimals()), FLOOR);
-                // marginally more penalizing than its sibling calculation that uses _quantity()
-                // because does not intermediately CEIL as part of the division
-            } catch (bytes memory errData) {
-                // untested:
-                //     OOG pattern tested in other contracts, cost to test here is high
-                // see: docs/solidity-style.md#Catching-Empty-Data
-                if (errData.length == 0) revert(); // solhint-disable-line reason-string
-            }
+            // {tok} = {BU} * {ref/BU} / {ref/tok}
+            quantities[i] = safeMulDivFloor(amount, refAmtsAll[i], collsAll[i].refPerTok()).shiftl_toUint(
+                int8(collsAll[i].erc20Decimals()),
+                FLOOR
+            );
+            // marginally more penalizing than its sibling calculation that uses _quantity()
+            // because does not intermediately CEIL as part of the division
```

**Why it stops the exploit.** After governance unregisters USDT, `assetRegistry.size()` is 2 and basket nonce 1 still names USDC, USDT and DAI. The old code appended USDT and then wrote index 2. The patched code calls `toAsset(USDT)`, which reverts with `erc20 unregistered`, and the catch skips that token. The same `quoteCustomRedemption([1], [1e18], 1e18)` returns USDC `900000` (0.9 USDC) and DAI `50000000000000000` (0.05 DAI). The current basket (nonce 2) still quotes DAI `900000000000000000` and USDC `100000`, matching `quote(1e18, FLOOR)`. In the Playground, `run()` records the 3-asset quote, unregisters USDT, gets the 2-asset quote back, and `require(proven, "DoS not demonstrated")` reverts. Profit stays 0.

**Provenance.** Code4rena H-01. tbrent's confirmed alternative was to run `toAsset` before pushing into `erc20sAll` and to cache the collateral, so the return list omits unregistered ERC20s instead of returning them with quantity 0. Reserve shipped that in 3.0.0 ([PR #857](https://github.com/reserve-protocol/protocol/pull/857)); the mitigation review confirmed a token is not added unless it is registered. This snapshot still uses `safeMulDivFloor` and the error string `portions does not mirror basketNonces`. The 3.0.0 function also renamed that string and switched the quantity math to a `Fix` `.safeMulDiv` method this commit does not have. Those edits are not part of this bug. The patched copies retarget relative imports so they compile from `patch/src`; those lines do not change the quote. `BasketHandlerP1` is created by the exploit and has no Playground source view, so "Go to the fix" stops on the second `quoteCustomRedemption` call. via-IR shares that try line with the first quote; entry 8 is the call after `unregister`.

**Verified with Foundry.** Patched handler: [patch/src/src/reserve/target/p1/BasketHandler.sol](patch/src/src/reserve/target/p1/BasketHandler.sol). The playground exploit imports it from [patch/src/test/27331-h-01-custom-redemption-might-revert-if-old-assets-were-unreg.sol](patch/src/test/27331-h-01-custom-redemption-might-revert-if-old-assets-were-unreg.sol). Tests: [test/27331-h-01-custom-redemption-might-revert-if-old-assets-were-unreg_patch.sol](test/27331-h-01-custom-redemption-might-revert-if-old-assets-were-unreg_patch.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_customRedemption_bricked_after_old_asset_unregistered` (control, original code) | PASS: the 3-asset quote succeeds, then the same request reverts index-out-of-bounds after USDT is unregistered |
| `test_patched_exploitBlocked` (same sequence, patched code) | PASS: nonce 1 returns USDC `900000` and DAI `50000000000000000`; nonce 2 returns DAI `900000000000000000` and USDC `100000`, matching `quote()` |
| `test_patched_mixedPortionsSkipUnregistered` (half of each basket) | PASS: USDT is omitted; USDC `500000` and DAI `475000000000000000` |
| `test_patched_playgroundRunReverts` (Playground `run()`) | PASS: `run()` reverts with `DoS not demonstrated`; a direct unregister then quotes USDC `900000` and DAI `50000000000000000` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed `BasketHandlerP1`. "Go to the fix" stops on the second `quoteCustomRedemption`, where USDT is skipped and the quote returns. The run then reverts with `DoS not demonstrated`.

## Reproduction

```bash
_shared/run-poc/run_poc.sh 27331-h-01-custom-redemption-might-revert-if-old-assets-were-unreg_exp -vvvvv
```

Expected result: `1 passed`. See [`test/27331-h-01-custom-redemption-might-revert-if-old-assets-were-unreg_exp.sol`](test/27331-h-01-custom-redemption-might-revert-if-old-assets-were-unreg_exp.sol). The real audited sources are vendored under [`src/reserve/target/`](src/reserve/target/) (byte-identical to the audited commit); only the opaque collateral tokens, the collateral price plugin, and the `Main`/`BackingManager` infrastructure - none of which are part of the index-out-of-bounds bug - are minimal stand-ins in [`src/reserve/target/poc/PoCEnv.sol`](src/reserve/target/poc/PoCEnv.sol).

## Sources

- [AuditVault finding #27331](https://github.com/Auditware/AuditVault/blob/main/findings/27331-h-01-custom-redemption-might-revert-if-old-assets-were-unreg.md)
- [Reserve `BasketHandler.sol` @ `c4ec2473`](https://github.com/reserve-protocol/protocol/blob/c4ec2473bbcb4831d62af55d275368e73e16b984/contracts/p1/BasketHandler.sol#L391-L428)
- [Reserve mitigation PR #857](https://github.com/reserve-protocol/protocol/pull/857)
- [Code4rena 2023-06 Reserve report](https://code4rena.com/reports/2023-06-reserve)

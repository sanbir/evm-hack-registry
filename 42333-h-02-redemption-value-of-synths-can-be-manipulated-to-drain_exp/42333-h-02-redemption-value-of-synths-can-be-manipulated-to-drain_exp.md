# VaderPoolV2 synth redemption priced off manipulable spot reserves drains the pool

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain.md -->

> **Vulnerability classes:** vuln/defi/price-manipulation · vuln/oracle/spot-price · vuln/defi/direct-drain
>
> **Reproduction:** the test deploys the REAL, unmodified audited Vader dex-v2 stack (`VaderPoolV2`, `BasePoolV2`, `SynthFactory`, `Synth`, `LPWrapper`, `LPToken`, `VaderRouterV2`, `VaderMath`) vendored under `src/vader/` and executes the actual mint/redeem + router-swap attack. Only the opaque native/foreign ERC20s are minimal real tokens.

<!-- date: 2021-11 -->

## Root cause

`VaderPoolV2` prices synth **minting** and **redemption** off the pool's instantaneous, manipulable spot reserves via `VaderMath.calculateSwap` — with no manipulation-resistant oracle:

```solidity
// mintSynth
amountSynth = VaderMath.calculateSwap(nativeDeposit, reserveNative, reserveForeign); // @> spot-priced
// burnSynth
amountNative = VaderMath.calculateSwap(synthAmount, reserveForeign, reserveNative);  // @> spot-priced
```

Because the reserves used for pricing can be moved within the same transaction, an attacker can mint synths cheaply while native looks "valuable", then redeem them while native looks "cheap", withdrawing more native than they deposited. The finding's recommended fix is to stop pricing synths off spot reserves (use a manipulation-resistant oracle).

The exact audited source is vendored at [`src/vader/contracts/dex-v2/pool/VaderPoolV2.sol`](src/vader/contracts/dex-v2/pool/VaderPoolV2.sol) (`mintSynth` L126-167, `burnSynth` L169-219).

## Exploit walkthrough (real numbers)

A legitimate LP seeds a balanced **1,000 VADER / 1,000 USDC** pool (its 1,000 VADER is the drain target). The attacker (with 1,000 VADER + 8,000 USDC of working capital):

1. **Manipulate** — deposit lopsided liquidity `mintFungible(1 VADER, 8,000 USDC)`, spiking `reserveForeign` so native looks extremely valuable.
2. **Mint cheap** — `mintSynth(100 VADER)` mints ~8,257 synths against the manipulated reserves.
3. **Unwind** — `burnFungible` the attacker's LP, crashing `reserveForeign` back down (native now "cheap").
4. **Redeem dear** — `burnSynth` the synths for a large native payout at the crashed redemption price.
5. **Rebalance** — buy the foreign shortfall back through the REAL `VaderRouterV2`.

Net result (measured on-chain): the attacker ends **+97.46 VADER and +7.68 USDC richer** — a genuine value extraction in *both* assets — and the pool's native reserve is drained from 1,000 to ~902.5 VADER. The attack is repeatable while profitable.

> Note: a naive single "sell foreign → mint → buy foreign back → burn" swap cycle is NOT profitable against this AMM — `VaderMath.calculateSwap = x·X·Y/(x+X)²` is strictly harsher than constant product, so each manipulation swap is heavily value-taxing. The working attack manipulates reserves via near-conservative LP deposit/withdraw (which sidesteps the swap slippage) and only uses the router to rebalance the residual. The registry test asserts net-positive in BOTH assets to guarantee the profit is real, not an artifact of ignoring the foreign-asset cost.

```mermaid
sequenceDiagram
    participant L as Honest LP
    participant P as VaderPoolV2 (real)
    participant A as Attacker
    L->>P: mintFungible(1000, 1000)  seeds 1000/1000
    A->>P: mintFungible(1, 8000)  spike reserveForeign
    A->>P: mintSynth(100 VADER)  -> ~8257 synth (cheap)
    A->>P: burnFungible(LP)  crash reserveForeign back
    A->>P: burnSynth(8257 synth)  -> large native payout
    A->>P: router swap: rebalance foreign
    Note over A,P: Attacker nets +97.46 VADER + 7.68 USDC<br/>Pool native drained 1000 -> 902.5
```

## Fix

**Price synth mint and burn from a 30-minute TWAP of the pair price.** `mintSynth` and `burnSynth` still call `VaderMath.calculateSwap`, but the foreign/native price now comes from the pair's `priceCumulative` averaged over at least 30 minutes, applied to the live native reserve. Only the price is averaged: pool depth, and so slippage, still follows the live native reserve. `mintSynth` and `burnSynth` keep their selectors. A `SynthTwapObservation` mapping is appended after `queueActive`; `BasePoolV2._update` becomes `virtual` so `VaderPoolV2` can record observations.

```diff
+    function _update(
+        IERC20 foreignAsset,
+        uint256 balanceNative,
+        uint256 balanceForeign,
+        uint112 reserveNative,
+        uint112 reserveForeign
+    ) internal override {
+        super._update(
+            foreignAsset,
+            balanceNative,
+            balanceForeign,
+            reserveNative,
+            reserveForeign
+        );
+        if (balanceNative == 0 || balanceForeign == 0) return;
+        SynthTwapObservation storage obs = synthTwapObservation[foreignAsset];
+        uint32 ts = uint32(block.timestamp % 2**32);
+        (uint256 price0, , ) = cumulativePrices(foreignAsset);
+        if (!obs.initialized) {
+            obs.price0Cumulative = price0;
+            obs.timestamp = ts;
+            obs.initialized = true;
+            return;
+        }
+        unchecked {
+            uint32 elapsed = ts - obs.timestamp;
+            if (elapsed < _SYNTH_TWAP_PERIOD) return;
+            // Close the window: keep its average, then start the next one.
+            obs.price0Average = (price0 - obs.price0Cumulative) / elapsed;
+        }
+        obs.price0Cumulative = price0;
+        obs.timestamp = ts;
+    }
+
+    function _synthTwapReserves(
+        IERC20 foreignAsset
+    ) private view returns (uint256 reserveNative, uint256 reserveForeign) {
+        SynthTwapObservation storage obs = synthTwapObservation[foreignAsset];
+        (uint112 liveNative, uint112 liveForeign, uint32 lastTs) = getReserves(
+            foreignAsset
+        );
+        uint32 ts = uint32(block.timestamp % 2**32);
+        uint256 avgPrice0 = obs.price0Average;
+        unchecked {
+            uint32 elapsed = ts - obs.timestamp;
+            if (obs.initialized && elapsed >= _SYNTH_TWAP_PERIOD) {
+                // No update since the window matured: average the open window.
+                (uint256 price0, , ) = cumulativePrices(foreignAsset);
+                uint32 sinceLast = ts - lastTs;
+                if (sinceLast > 0 && liveNative != 0 && liveForeign != 0)
+                    price0 += ((uint256(liveForeign) << 112) / liveNative) * sinceLast;
+                avgPrice0 = (price0 - obs.price0Cumulative) / elapsed;
+            }
+        }
+        reserveNative = liveNative;
+        reserveForeign = (uint256(liveNative) * avgPrice0) >> 112;
+        require(
+            reserveNative != 0 && reserveForeign != 0,
+            "VaderPoolV2: Synth TWAP not ready"
+        );
+    }
```

`mintSynth` reads its reserves from `_synthTwapReserves` (`burnSynth` makes the same change):

```diff
-        (uint112 reserveNative, uint112 reserveForeign, ) = getReserves(
+        (uint112 liveNative, uint112 liveForeign, ) = getReserves(
             foreignAsset
         ); // gas savings
 
+        (uint256 reserveNative, uint256 reserveForeign) = _synthTwapReserves(
+            foreignAsset
+        );
+
         amountSynth = VaderMath.calculateSwap(
             nativeDeposit,
             reserveNative,
             reserveForeign
         );
```

Every pool update that finds the current window at least 30 minutes old stores that window's average price and opens a new window, so after the first 30 minutes a usable average always exists: back-to-back synth operations and a swap sent just before a redemption do not block it. `mintSynth` and `burnSynth` use the open window once it is 30 minutes old and the stored average otherwise; before the first window closes there is no average and they revert with `VaderPoolV2: Synth TWAP not ready`. Their own pool updates use the live reserves, as before.

**Why it stops the exploit.** The attack moves the reserves with a lopsided `mintFungible`, mints synths and redeems them after unwinding, all in one block. A reserve move gets weight in the average only from the moment it is made, so it adds nothing to an average read in the same block. In the recorded run the pool is seeded in the same block, so no average exists yet: `mintSynth` reverts with `VaderPoolV2: Synth TWAP not ready`, the run rolls back, the attacker extracts 0 and the pool still holds 1000 native. On a pool with a 30-minute history, the same four pool calls in one block mint 82.660 synths for 100 native at the pre-manipulation price, and the synths redeem for 43.696 native, less than was deposited.

**Provenance.** Finding H-02 recommends preventing synth minting or tying the rate to a manipulation-resistant oracle ([C4 2021-11 Vader](https://code4rena.com/reports/2021-11-vader)). The sponsor asked for a test and shipped no synth-pricing change; the December 2021 contest still priced `mintSynth`/`burnSynth` off spot reserves, and later `vader-protocol-v2` dropped synths from the pool. The patch keeps mint and burn and follows the fixed-window pattern of Uniswap's `ExampleOracleSimple` on the pool's existing `priceCumulative` accumulator; no external oracle is wired in the audited pool.

**Verified with Foundry.** Patched sources: [patch/src/test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain.sol](patch/src/test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain.sol). Test: [test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_patch.sol](test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_patch.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_manipulated_synth_redemption_drains_pool_native` (control, original code) | PASS: attacker +97.46 native and +7.68 foreign; pool native 1000 → 902.54 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `VaderPoolV2: Synth TWAP not ready`; pool native stays 1000; attacker balances unchanged. After a lopsided deposit left in place for 10 minutes, `mintSynth` still reverts and no synths are minted |
| `test_patched_warmTwapIgnoresSameBlockReserveMove` (same pool calls, 30-minute history) | PASS: 100 native mints 82.660 synths at the pre-manipulation price; they redeem for 43.696 native |
| `test_patched_mintAndBurnSynthStillWork` (ordinary use) | PASS: 30 minutes after seeding, 100 native mints 82.644 synths (the 1:1 price); a second user mints 45.747 synths for 50 native one minute later; the first user redeems half in the same block for 38.505 native; five redemptions, each right after a dust swap in a new 30-minute window, all succeed; the rest redeems for 41.579 native |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops in `_synthTwapReserves`, where `mintSynth` finds no 30-minute average and reverts.

## Reproduction

```bash
_shared/run-poc/run_poc.sh 42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_exp -vvvvv
```

Expected: `1 passed`. The assertions in [`test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_exp.sol`](test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_exp.sol) require the attacker's net native > 0 **and** net foreign >= 0 (a true profit), and that the pool's native reserve strictly decreased.

## Sources

- [AuditVault finding #42333](https://github.com/Auditware/AuditVault/blob/main/findings/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain.md)
- [code-423n4/2021-11-vader `VaderPoolV2.sol` (commit 607d2b9)](https://github.com/code-423n4/2021-11-vader/blob/607d2b9e253d59c782e921bfc2951184d3f65825/contracts/dex-v2/pool/VaderPoolV2.sol#L126-L167)

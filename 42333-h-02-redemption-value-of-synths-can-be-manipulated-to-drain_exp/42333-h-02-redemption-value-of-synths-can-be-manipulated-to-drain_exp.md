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

**Take synth minting and redemption off VaderPoolV2's external interface.** `mintSynth` and `burnSynth` leave the `IVaderPoolV2` interface and become `internal` in `VaderPoolV2`, so no caller can reach them. Vader's own fix went further and deleted them: after the audit it removed synths from the pool ([vader-protocol-v2 commit 05634e2](https://github.com/vetherasset/vader-protocol-v2/commit/05634e2bf23194f7f2d91904a05569fac7f78065)). Nothing in the pool calls the two functions, so making them internal has the same effect with a much smaller diff. The storage layout and the deployment stay the same: the patch keeps the `synthFactory` variable and the three-argument `initialize`, which 05634e2 also dropped. The patched copy of the exploit reaches the old selectors through a two-function `IVaderPoolV2Synths` interface appended to the file, so it sends the same calldata; its comments now mark that the patched pool refuses the synth mint.

```diff
     function cumulativePrices(
         IERC20 foreignAsset
     ) external view returns (
         uint256 price0CumulativeLast,
         uint256 price1CumulativeLast,
         uint32 blockTimestampLast
     );
-
-    function mintSynth(
-        IERC20 foreignAsset,
-        uint256 nativeDeposit,
-        address from,
-        address to
-    ) external returns (uint256 amountSynth);
-
-    function burnSynth(
-        IERC20 foreignAsset,
-        uint256 synthAmount,
-        address to
-    ) external returns (uint256 amountNative);
 
     function mintFungible(
```

```diff
-    /*
+    /* FIX: internal, no external caller can mint synths (Vader removed synths, 05634e2).
      * @dev Allows minting of synthetic assets corresponding to the {foreignAsset} based
...
     function mintSynth(
         IERC20 foreignAsset,
         uint256 nativeDeposit,
         address from,
         address to
     )
-        external
-        override
+        internal
         nonReentrant
         supportedToken(foreignAsset)
         returns (uint256 amountSynth)
...
-    /*
+    /* FIX: internal, no external caller can redeem synths (Vader removed synths, 05634e2).
      * @dev Allows burning of synthetic assets corresponding to the {foreignAsset}
...
     function burnSynth(
         IERC20 foreignAsset,
         uint256 synthAmount,
         address to
-    ) external override nonReentrant returns (uint256 amountNative) {
+    ) internal nonReentrant returns (uint256 amountNative) {
```

**Why it stops the exploit.** The attack mints synths at a spot rate it has just moved with a lopsided `mintFungible`, and redeems them at the rate left after unwinding. With `mintSynth` and `burnSynth` unreachable there is no synth rate to move. The exploit's `mintSynth` call matches no external function and the pool has no fallback, so the call reverts with empty data and `run()` reverts with it: the pool keeps its 1000 native and the attacker's balances do not change. This does not depend on the pool's state: the same `run()` against a pool that is 30 minutes old and has seen a swap reverts the same way.

**Provenance.** Finding H-02 recommends preventing synth minting or tying the rate to a manipulation-resistant oracle ([C4 2021-11 Vader](https://code4rena.com/reports/2021-11-vader)). Vader first made `mintSynth` and `burnSynth` router-only ([commit 42fb971](https://github.com/vetherasset/vader-protocol-v2/commit/42fb97108418766bbcbd3f51de613aa2445040cd)) and then removed synths from the pool, its interface and the router in commit 05634e2. The patch applies the pool part of 05634e2, with the functions made internal instead of deleted. A correction to the walkthrough above: most of this PoC's measured profit does not come from synth pricing. Its lopsided `mintFungible`/`burnFungible` plus the router rebalance, with no synth calls, nets 82.969 native and 5.972 foreign on the original code, and the same on the patched pool. The synth leg adds the other 14.489 native and 1.712 foreign. That liquidity path is not part of H-02, and this patch does not change it.

**Verified with Foundry.** Patched sources: [patch/src/test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain.sol](patch/src/test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain.sol). Test: [test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_patch.sol](test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_patch.sol).

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_manipulated_synth_redemption_drains_pool_native` (control, original code) | PASS: attacker +97.458 native and +7.685 foreign; pool native 1000 → 902.542 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; pool native stays 1000; attacker balances unchanged; no synth exists |
| `test_patched_exploitBlockedOnWarmPool` (same attack, pool 30 minutes old after a swap) | PASS: `run()` reverts with empty data; pool and attacker balances unchanged |
| `test_patched_liquidityAndSwapsStillWork` (ordinary use) | PASS: a 10-native router swap pays the `calculateSwap` amount (9.803 foreign); a second LP adds 100 native at the pool ratio and withdraws 99.991 native and 98.030 foreign; a user's `mintSynth` call reverts and keeps the user's native |
| `test_patched_lpOnlyPathIsOutsideThisFix` (exploit steps without synths, patched code) | PASS: nets 82.969 native and 5.972 foreign, the same as on the original code |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed pool. "Go to the fix" stops inside `VaderPoolV2` on its contract line (1351), where solc places the function dispatch: the `mintSynth` selector matches no external function, so the pool reverts with empty data. "Watch the exploit fail" then shows the revert returning to the exploit's `mintSynth` call (line 2164).

## Reproduction

```bash
_shared/run-poc/run_poc.sh 42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_exp -vvvvv
```

Expected: `1 passed`. The assertions in [`test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_exp.sol`](test/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain_exp.sol) require the attacker's net native > 0 **and** net foreign >= 0 (a true profit), and that the pool's native reserve strictly decreased.

## Sources

- [AuditVault finding #42333](https://github.com/Auditware/AuditVault/blob/main/findings/42333-h-02-redemption-value-of-synths-can-be-manipulated-to-drain.md)
- [code-423n4/2021-11-vader `VaderPoolV2.sol` (commit 607d2b9)](https://github.com/code-423n4/2021-11-vader/blob/607d2b9e253d59c782e921bfc2951184d3f65825/contracts/dex-v2/pool/VaderPoolV2.sol#L126-L167)

# FCNY — collateral is priced off the manipulable CAKE/FAIR slot0 spot, so a dust deposit mints 628,740 FCNY

> **Vulnerability classes:** vuln/oracle/manipulable-spot-collateral · vuln/defi/flash-loan-price-manipulation · vuln/oracle/missing-twap
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks BNB Chain at block 139,705,029 and `[PASS] testExploit` plus `[PASS] testControl_NoPumpMintReverts`.

---

## Key info

| | |
|---|---|
| **Loss** | **628,740 FCNY over-minted** (net of the 0.2% fee) against **~0.0000881 FAIR** of real collateral — near-unbacked bad debt. On-chain the attacker dumped it across ~8 DEX pools for **16,225.956638 USDT** in the first tx; this single-pool PoC slice realizes **1,360.577541 USDT**, which the seedless Playground reproduces to the wei. |
| **Vulnerable contract** | FCNY collateral vault [`0x1100A68cf17C6cf8Ebc7699836B1b2Bf0cdD9999`](https://bscscan.com/address/0x1100a68cf17c6cf8ebc7699836b1b2bf0cdd9999) (impl `0x6eCf4a7C5E74E15A7dB15e0b7c067CD039541294`) via its price oracle `0x3C603224f9c4621F9C1a906665E4388CF0b3D8d7` |
| **Price pool** | PancakeSwap V3 CAKE/FAIR [`0xD45ACD0308552bb426dc44a5aA45c7332D676488`](https://bscscan.com/address/0xd45acd0308552bb426dc44a5aa45c7332d676488) (collateral priced off slot0 spot) |
| **Flash source** | PancakeSwap V3 CAKE/WBNB [`0xAfB2Da14056725E3BA3a30dD846B6BBbd7886c56`](https://bscscan.com/address/0xafb2da14056725e3ba3a30dd846b6bbbd7886c56) (2000 CAKE flash) |
| **Attack tx** | [`0xb9c35d1edd15e8ace0b4484a849bbd2af52e29e477ac458e1692137a245119e7`](https://bscscan.com/tx/0xb9c35d1edd15e8ace0b4484a849bbd2af52e29e477ac458e1692137a245119e7) (block 139705306) |
| **Chain / block / date** | BNB Chain / fork block **139,705,029** (one block before the attacker's own collateral deposit) / 2026-12-16 |

## TL;DR

The FCNY vault lets a user deposit FAIR as collateral and mint FCNY up to `maxMintable(user)`. That limit comes from `collateralValueUsd(user)`, which prices the deposited FAIR from the **live slot0 spot** of the CAKE/FAIR PancakeSwap V3 pool (composed with a Chainlink CAKE/USD feed). There is no TWAP and no deviation guard on the collateral leg — only the *minted* FCNY side uses a 30-minute TWAP, so only the collateral is manipulable.

The attacker deposits a dust amount of FAIR — 0.0000881 FAIR, which supports under 1 FCNY of mint capacity at the honest spot. Then, in a second transaction, it flash-borrows 2000 CAKE, swaps it into the CAKE/FAIR pool to push the slot0 spot down to `sqrtPriceX96 = 8e19`, and the vault now values that same dust at `maxMintable ≈ 3.16e32` (about 316 trillion FCNY). It mints **628,740 FCNY** through the ordinary public `mintFCNY` path (three calls, each under the per-tx USD cap), sells the FAIR back so the price reverts, and repays the flash loan. The vault is left holding 628,740 FCNY of freshly minted supply backed by cents of FAIR — the bad debt.

Two operational speed bumps shape the attack but do not stop it: a **FAIR collateral cap** (consumed entirely by the attacker's own dust deposit — `totalCollateral(FAIR)` was 0 before block 139705030) and a **5-second deposit→mint delay** (`DepositTooRecent`), which is why the on-chain attack spans two transactions 276 blocks / 125 seconds apart. The PoC reproduces both: a fresh contract deposits into the empty cap, time advances by the real gap, then the single-tx manipulation runs.

The negative control deposits the identical dust, waits the delay, and mints **without** the pump — `mintFCNY(300000)` reverts `NotHealthy`, isolating the slot0 pump as the sole enabler.

## The call

`maxMintable` is derived from the borrow limit, which is derived from `collateralValueUsd`, which reads the pool spot for the collateral asset:

```solidity
function maxMintable(address user) public view returns (uint256) {
    uint256 limitUsd = _borrowLimitUsd(user);        // <- from collateralValueUsd(user)
    uint256 debtUsd = _debtValueUsd(user);
    if (limitUsd <= debtUsd) return 0;
    uint256 cnyUsd = oracle.getCnyUsdPriceX18();
    return ((limitUsd - debtUsd) * 1e18) / cnyUsd;
}
// _borrowLimitUsd -> VaultValuation.positionUsd -> oracle.getPriceUsdX18(FAIR)
// getPriceUsdX18(FAIR) reads the CAKE/FAIR pool's INSTANT slot0 sqrtPrice — no TWAP, no deviation guard.
```

At the honest spot, 0.0000881 FAIR → `maxMintable ≈ 0.0000587 FCNY`. After the flash-funded swap pushes slot0 to `8e19`, the **same** deposit → `maxMintable ≈ 3.16e14 FCNY`, a jump of ~18 orders of magnitude that comes entirely from the manipulated spot. `mintFCNY` trusts it and mints.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant P as CAKEFAIRpool
    participant V as FCNYVault
    participant F as FlashPool
    A->>P: buy dust FAIR with seed CAKE
    A->>V: depositCollateral dust FAIR
    Note over A,V: wait 5s delay (276 blocks)
    A->>F: flash borrow 2000 CAKE
    A->>P: swap CAKE to FAIR pump slot0 spot
    A->>V: mintFCNY 628740 against inflated value
    A->>P: sell FAIR back price reverts
    A->>F: repay flash loan
    Note over A,V: vault left with 628740 FCNY bad debt
```

## Fix

**Price the collateral leg from a manipulation-resistant source, not the instant slot0 spot.** The vault already prices the minted FCNY side on a 30-minute TWAP; the oracle must do the same for the collateral asset — read the pool's `observe()` TWAP (or guard the spot against it) so a single swap cannot move the valuation. The one-point change is at the oracle's price read for pool-priced assets:

```diff
 function getPriceUsdX18(address asset) external view returns (uint256) {
     PoolConfig memory c = poolOf[asset];
-    // collateral leg: trust the instant slot0 spot
-    (uint160 sqrtPriceX96, , , , , , ) = IUniswapV3Pool(c.pool).slot0();
-    uint256 poolPriceX18 = _priceFromSqrt(sqrtPriceX96, c);
+    // collateral leg: use the same TWAP window as the FCNY side, so a single
+    // swap cannot move the valuation within one block/transaction
+    uint32[] memory ago = new uint32[](2);
+    ago[0] = c.twapWindow; ago[1] = 0;                 // e.g. 1800s, as the FCNY side already uses
+    (int56[] memory tc, ) = IUniswapV3Pool(c.pool).observe(ago);
+    int24 avgTick = int24((tc[1] - tc[0]) / int56(uint56(c.twapWindow)));
+    uint256 poolPriceX18 = _priceFromTick(avgTick, c);
     return (poolPriceX18 * _cakeUsdX18()) / 1e18;
 }
```

**Why it stops the exploit.** The over-mint needs `maxMintable` to jump from < 1 FCNY to > 630,000 FCNY within one transaction, which only happens because the spot is read at the instant the attacker has pushed it. A TWAP over a window averages the pump out to nothing over a single block, so the dust FAIR keeps valuing at cents, `maxMintable` stays under 1 FCNY, and `mintFCNY(300000)` reverts `NotHealthy` — exactly like the negative-control test. An equivalent minimal fix is a **spot-vs-TWAP deviation guard** (reject or clamp the collateral price when the instant spot deviates from the window TWAP beyond a few percent); the TWAP read is the smaller change and matches what the protocol already does for the FCNY leg.

> **Provenance.** The vault implementation (`FCNYCollateralVaultUpgradeableV3`) is verified on BscScan; its price oracle `0x3C603224f9c4621F9C1a906665E4388CF0b3D8d7` is **not** verified, so the diff above is the recommended patch at the oracle's price read, not a fix the project is known to have shipped. No privileged role is used anywhere in the attack — `depositCollateral` and `mintFCNY` are the ordinary public paths, and the vault is FCNY's authorized minter, so the mint is normal protocol behaviour against a corrupted valuation.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-FCNY_exp -vv
```

`testExploit` asserts the exact over-mint — `628,740 FCNY` net (630,000 gross) backed by only `0.0000881 FAIR` — and that the realized USDT (measured 1,360.577541027085732241) dwarfs the sub-cent seed after the 2000 CAKE flash loan is repaid in full. `testControl_NoPumpMintReverts` deposits the same dust, waits the same delay, and mints **without** the pump; `mintFCNY(300000)` reverts `NotHealthy`, isolating the slot0-spot pump as the sole source of the over-mint.

# sBOLD — swap credits BOLD that the approved collateral never paid for

> **Vulnerability classes:** vuln/defi/share-inflation · vuln/logic/swap-check
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). The trace forks Ethereum mainnet at block 26,441,928 and `[PASS] testExploit` plus `[PASS] testControl_DepositRedeemNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **4.219135442551128639 WETH**, **5.768363658222702678 wstETH**, and **0.388632737229426117 rETH** on one representative transaction. The campaign is reported near **$3.43M** across about 34 transactions |
| **Vault** | sBOLD [`0x50bd66d59911f5e086ec87ae43c811e0d059dd11`](https://etherscan.io/address/0x50Bd66D59911F5e086Ec87aE43C811e0D059DD11) |
| **Example tx** | [`0xaa3c7f00c5e449abb4d871b3fdad91e44d6a61c7d83c36eff23faf783d4e84cf`](https://etherscan.io/tx/0xaa3c7f00c5e449abb4d871b3fdad91e44d6a61c7d83c36eff23faf783d4e84cf) |
| **Chain / block / date** | Ethereum mainnet / fork block **26,441,928** / 2026-11-18 |

## TL;DR

sBOLD is an ERC-4626 vault over Liquity V2 BOLD stability pools. `swap()` is permissionless. It approves a stability-pool token to a fixed 1inch v6 adapter and then only checks that the vault's BOLD balance rose by at least `minOut`. The adapter's generic swap lets the caller name the executor. The attacker names their own contract, which delivers BOLD from a Liquity trove. The approved collateral is not spent on the first swap, and the second swap pulls the prefunded WETH back out through the leftover approval.

Each cycle deposits 9,000,000 BOLD, transfers 4 WETH into the vault so `totalAssets` counts it, injects BOLD, redeems the shares at the higher rate, and recovers the 4 WETH. After eight cycles the skim is about 21,480 BOLD. Redeeming that BOLD through Liquity's collateral registry pays the three collateral tokens above, and the BOLD balance returns to about zero.

A deposit of 8,000,000 BOLD followed by a redeem, with no swap, returns less than was deposited.

## The call

```solidity
// The vault approves collateral, then accepts any BOLD balance increase.
SBOLD.swap(sd, address(this)); // @> VULN: the executor delivers BOLD the collateral did not pay
```

## Diagrams

```mermaid
sequenceDiagram
    participant E as Exploit
    participant V as sBOLD
    participant L as Liquity V2
    E->>L: flash-borrow 10000 wstETH and open a trove
    E->>V: deposit 9M BOLD for shares
    E->>V: transfer 4 WETH so totalAssets counts it
    E->>V: swap with a self-executor that sends BOLD
    V->>E: redeem the shares at the higher rate
    E->>V: swap again and pull the 4 WETH back
    E->>L: redeem the BOLD skim for WETH, wstETH, and rETH
```

## Fix

**Require each swap to spend exactly the approved collateral and clear the leftover approval.**
`SwapLogic._execute` records the vault's collateral balance before the adapter call. After the
call it resets the adapter's allowance to zero, and it reverts with a new library error,
`CollateralNotSpent`, unless exactly `_inAmount` of the collateral left the vault. The BOLD
`minOut` check stays. Nothing else changes: no storage, interface or constructor change. The
patched `swap()` and the owner-only `rebalanceSPs()` both go through `_execute`.

```diff
         IERC20 dst = IERC20(_dst);
         // Get balance before the swap
         uint256 balance0 = dst.balanceOf(address(this));
+        // Get `src` balance before the swap
+        uint256 srcBalance0 = IERC20(_src).balanceOf(address(this));
         // Approve `_inAmount` for `adapter`
         IERC20(_src).approve(_adapter, _inAmount);
         // Execute swap
         (bool success, bytes memory data) = _adapter.call(_swapData);
         // Revert on failed swap
         if (!success) revert ISBold.ExecutionFailed(data);
+        // Clear any allowance the adapter did not use
+        IERC20(_src).approve(_adapter, 0);
+        // Revert unless the adapter took exactly `_inAmount` of `src`
+        uint256 srcBalance1 = IERC20(_src).balanceOf(address(this));
+        if (srcBalance1 + _inAmount != srcBalance0) revert CollateralNotSpent(srcBalance0, srcBalance1);
         // Get balance after the swap
         uint256 balance1 = dst.balanceOf(address(this));
...
         return amountOut;
     }
+
+    /// @notice Thrown when a swap did not spend exactly the approved amount of collateral.
+    error CollateralNotSpent(uint256 balanceBefore, uint256 balanceAfter);
 }
```

**Why it stops the exploit.** Each cycle depends on a swap that delivers BOLD without selling
anything. In swap1 the vault approves its 4 WETH to 1inch, but the 1inch order names a dummy
source token, so the attacker's executor sends 7,159 BOLD and takes no WETH. With the fix, the
vault still holds the 4 WETH after the call, so the first swap of the first cycle reverts with
`CollateralNotSpent(4 WETH, 4 WETH)`. The share price is never pumped and no shares are redeemed
at a higher price. swap2's route is closed as well: the allowance is cleared after every swap, so
no leftover WETH approval remains for a later order to pull. The whole transaction reverts. The
attacker gets no WETH, wstETH or rETH, and `totalAssets` stays at 3,428,803.95 BOLD.

**Provenance.** K3 Capital's post-mortem
([X thread](https://x.com/k3_capital/status/2123395654214967426)) traces the loss to
`_execute`. It checked that enough BOLD arrived, but not that the collateral left, and it left the
router approval in place. Certora's
[analysis](https://www.certora.com/blog/provable-sbold-exploit-leftover-approval-attack) gives
the same fix as pseudocode: read the collateral balance before the call, set the router approval
to 0 after it, and require the collateral spent to equal the amount in. K3 did not deploy a fixed
sBOLD; the vault stayed paused. So the Solidity above is ours, written to that description. The
analysis also notes that collateral sent straight to the vault still counts in the share price.
This patch removes the named cause, the unchecked swap, and does not change that valuation.

**Verified with Foundry.** The patched source
([patch/src/contracts/libraries/logic/SwapLogic.sol](patch/src/contracts/libraries/logic/SwapLogic.sol))
is compiled into `sBold` with the on-chain contract's exact compiler settings, immutables carried
over. It is etched over the live vault at the fork block
([patch/runtime/](patch/runtime/0x50bd66d59911f5e086ec87ae43c811e0d059dd11.hex)).
[test/sBOLD_patch.sol](test/sBOLD_patch.sol) runs the Playground exploit
([test/2026-11-sBOLD.sol](test/2026-11-sBOLD.sol)) against both versions:

```bash
_shared/run_poc.sh 2026-11-sBOLD_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsVault` (control, original code) | PASS: attacker gets 4.219135442551128639 WETH, 5.768363658222702678 wstETH, 0.388632737229426117 rETH; `totalAssets` 3,428,803.95 → 3,403,816.57 BOLD |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `CollateralNotSpent(4e18, 4e18)`; attacker gets nothing; `totalAssets`, share rate and vault BOLD unchanged |
| `test_patched_honestSwapSpendsCollateral` (swap still works) | PASS: an honest executor takes exactly 4 WETH and pays BOLD; the BOLD is deposited (`totalAssets` 3,435,963.11 → 3,436,803.95); WETH allowance to 1inch is 0 afterwards |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" jumps to the balance check in `SwapLogic`
where the first fake swap reverts.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-11-sBOLD_exp -vv
```

`testExploit` asserts the three collateral nets. `testControl_DepositRedeemNoProfit` asserts a plain deposit and redeem does not profit.

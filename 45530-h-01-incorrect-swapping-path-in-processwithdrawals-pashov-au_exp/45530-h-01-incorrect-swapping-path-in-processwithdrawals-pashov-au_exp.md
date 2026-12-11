# GammaSwap: processWithdrawals always swaps along path1

> **Vulnerability classes:** `vuln/logic/wrong-condition`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/45530-h-01-incorrect-swapping-path-in-processwithdrawals-pashov-au.md -->
<!-- date: 2024-12 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | Router takes 100 WETH. The withdraw vault receives 0 WETH instead of 200 |
| **Vulnerable contract** | `GammaVault.processWithdrawals` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-12 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | base-token swap is hardcoded to path1 |

## TL;DR

When the asset token is token1, the base balance is token0. On Ethereum, WETH is token1 and USDC is token0, so the sell path for the base token is path0. `processWithdrawals` still passes `path1`. The router sells 100 WETH into USDC. The vault's WETH balance is then 0, and the withdraw vault receives nothing.

## The vulnerable code

```solidity
router.swapExactTokensForTokens(
    baseBalance,
    0,
    path1, // @> VULN: path1 even when the asset token is token1
    address(this),
    type(uint256).max
);
```

```diff
- path1,
+ isAssetToken0 ? path1 : path0,
```

## Root cause

`baseBalance` already switches on `isAssetToken0`, but the path argument does not. path1 is the token1 path. Using it while the base token is token0 sells the asset instead of the base.

## Preconditions

- Asset token is WETH, `isAssetToken0` is false, so the base token is USDC.
- The vault holds 100 USDC and 100 WETH and has approved the router for both.
- path0 is USDC to WETH. path1 is WETH to USDC.

## Attack walkthrough

1. `processWithdrawals` reads a base balance of 100 USDC.
2. The router is called with path1 and that amount.
3. The router pulls 100 WETH from the vault and returns 100 USDC.
4. The vault's WETH balance is 0, so the transfer to the withdraw vault sends 0.
5. The router holds 300 WETH, up 100.
6. The control passes path0 and the withdraw vault receives 200 WETH.

## Diagrams

```mermaid
flowchart TD
    A["Vault holds 100 USDC and 100 WETH"] --> B["Base balance is the USDC"]
    B --> C["VULN swap uses path1"]
    C --> D["Router pulls 100 WETH"]
    D --> E["Withdraw vault receives 0 WETH"]
    B --> F["Control uses path0"]
    F --> G["Withdraw vault receives 200 WETH"]
```

## Impact

Withdrawers are paid in the asset token. This run pays them 0 WETH instead of 200. The 100 WETH that should have stayed, plus the 100 WETH the correct swap would have bought, never reaches the withdraw vault. The router keeps the 100 WETH it pulled.

## Fix

**Sell the base token along path0 when the asset token is token1.** The swap in
`processWithdrawals` now passes `isAssetToken0 ? path1 : path0` instead of always `path1`, so the
path follows the same switch that already picks `baseBalance`. That is the only change: the storage
layout, the interface and the rest of the function are as before.

```diff
     function processWithdrawals(bytes memory path0, bytes memory path1) external {
         uint256 baseBalance = isAssetToken0 ? token1.balanceOf(address(this)) : token0.balanceOf(address(this)); // S2
         if (baseBalance > 0) {
-            router.swapExactTokensForTokens(baseBalance, 0, path1, address(this), type(uint256).max); // @> VULN: S5 path1 even when asset is token1
+            router.swapExactTokensForTokens(baseBalance, 0, isAssetToken0 ? path1 : path0, address(this), type(uint256).max); // FIX: sell the base token along its own path (path0 when the asset is token1)
             uint256 assetBalance = assetToken.balanceOf(address(this));
             assetToken.transfer(withdrawVault, assetBalance);
         }
```

**Why it stops the exploit.** The harm is the wrong-way swap: with WETH as token1, `path1` makes
the router pull 100 WETH from the vault for the 100 USDC base amount, and the withdraw vault is paid
0 WETH. With the fix the call uses `path0` (USDC to WETH): the router pulls the 100 USDC and pays
100 WETH, the vault holds 200 WETH and forwards all of it. The run's check that the withdraw vault
got 0 WETH (`require(received == 0)`) reverts with `withdraw vault got WETH`, so the router keeps
its 200 WETH and takes none. Calling `processWithdrawals` on the same state outside the exploit's
checks pays the withdraw vault 200 WETH.

**Provenance.** Pashov Audit Group's recommendation for H-01
([report](https://github.com/pashov/audits/blob/master/team/md/GammaSwap-security-review_2024-12-30.md)):
choose the path from `isAssetToken0`. The report names a fixes-review commit in
`gammaswap/v1-vaults`, but that repository is not public, so the change GammaSwap shipped could not
be checked; the patch applies the recommendation as written. Note that the PoC's existing control
test (`test_control_path0_delivers_200_weth`) runs the original, unpatched vault with the USDC-to-WETH
path passed as `path1`; it shows the correct direction, not the patched contract. The patched
contract is tested below.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/45530-h-01-incorrect-swapping-path-in-processwithdrawals-pashov-au.sol](patch/src/test/45530-h-01-incorrect-swapping-path-in-processwithdrawals-pashov-au.sol);
[test/45530-h-01-incorrect-swapping-path-in-processwithdrawals-pashov-au_patch.sol](test/45530-h-01-incorrect-swapping-path-in-processwithdrawals-pashov-au_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_wrong_path_delivers_zero_weth` (control, original code) | PASS: withdraw vault gets 0 WETH, router holds 300 WETH, vault holds 200 USDC |
| `test_patched_exploitBlocked` (same run, patched code) | PASS: `run()` reverts with `withdraw vault got WETH`; router keeps 200 WETH; the same call then pays the withdraw vault 200 WETH |
| `test_patched_assetToken0StillSellsAlongPath1` (functionality) | PASS: with WETH as token0 the base USDC is still sold along `path1`; withdraw vault gets 200 WETH |
| `test_patched_assetToken1PaysWithdrawVault` (functionality) | PASS: 5 WETH held + 30 USDC sold pays 35 WETH; no base balance means no swap and no payout |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the swap call that now passes `path0`.

## How to reproduce

```bash
cd 45530-h-01-incorrect-swapping-path-in-processwithdrawals-pashov-au_exp
forge test -vv
```

`output.txt` is the captured passing run. The control test checks the recommended fix.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/45530-h-01-incorrect-swapping-path-in-processwithdrawals-pashov-au.md
- Report: https://github.com/pashov/audits/blob/master/team/md/GammaSwap-security-review_2024-12-30.md
- Provenance: Pashov GammaSwap review dated 2024-12-30. The blamed path1 argument is quoted from processWithdrawals.

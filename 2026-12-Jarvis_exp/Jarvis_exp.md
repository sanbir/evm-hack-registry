# Jarvis — a lending module books collateral from steakUSDC.maxWithdraw while the vault is flash-drained

> **Vulnerability classes:** vuln/defi/flash-loan-manipulation · vuln/oracle/manipulable-liquidity-read · vuln/logic/incorrect-collateral-accounting
> **Reproduction:** the PoC compiles and runs in an isolated Foundry project at [this folder](.). Full verbose trace: [output.txt](output.txt). It forks Base at the attack transaction (block 70,454,311) and `[PASS] testExploit` plus `[PASS] testControl_NoDrainNoProfit`.

---

## Key info

| | |
|---|---|
| **Loss** | **~8.3K USDC** of LP collateral left the pool; **1,000.880589 USDC** of it went to the attacker (the rest moved into the pool's unclaimed DAO commission). The seedless Playground nets the same 1,000.880589 USDC. |
| **Vulnerable contract** | MorphoModule [`0x63ec2b83b5090d99f37b535c74bf6124013a0cb3`](https://basescan.org/address/0x63ec2b83b5090d99f37b535c74bf6124013a0cb3#code) |
| **Victim** | Jarvis jEUR multi-LP pool [`0x67aEFc812Ec0A83A327C05d6E7913C35b48BfB94`](https://basescan.org/address/0x67aefc812ec0a83a327c05d6e7913c35b48bfb94#code) and its LPs (collateral held in steakUSDC, a MetaMorpho vault) |
| **Attack tx** | [`0x252e8cae1134bca20a6630ae4c0c6a6e17a8e05aa75e706d12e528d07c349609`](https://basescan.org/tx/0x252e8cae1134bca20a6630ae4c0c6a6e17a8e05aa75e706d12e528d07c349609) |
| **Chain / block / date** | Base / fork at the attack tx in block **70,454,311** / 2026-12-14 |

## TL;DR

The Jarvis jEUR multi-LP pool keeps its USDC collateral in **steakUSDC**, a MetaMorpho (ERC-4626) vault over Morpho Blue. The pool's **MorphoModule** does not track collateral by the pool's steakUSDC share balance. Instead it infers how much USDC a withdraw moved out of the pool from `steakUSDC.maxWithdraw(pool)` — and `maxWithdraw` on a MetaMorpho vault is **capped by the idle USDC Morpho Blue is holding right now**, not by the pool's actual share value.

That makes the collateral accounting readable by anyone who can momentarily empty Morpho Blue of USDC — which a Morpho flash loan does for free:

1. Flash-borrow 45,142.91 USDC from Morpho Blue and mint jEUR with all of it (opening a position to redeem/liquidate against).
2. Take a **nested** Morpho flash loan of ~185.5M USDC — almost all of Morpho Blue's USDC — and, *inside* that callback, redeem **0.01 jEUR**. Because Morpho Blue is empty, `steakUSDC.maxWithdraw(pool)` has collapsed, so the module books thousands of USDC as "withdrawn". The pool's `collateralDeposited` and the LPs' collateral drop with it. Repay the nested loan and call `updatePositions()`, which treats the missing USDC as **interest** and splits it between the pool and the DAO commission.
3. Repeat the nested drain once more. The main LP is now under its collateral requirement, so **liquidate** it with the jEUR on hand, redeem the rest, and repay the outer loan. The USDC left over is the drained collateral.

One flash-loaned round trip extracts **1,000.880589 USDC** to the attacker. The negative control runs the same flash-borrow-and-mint entry **without** the two nested drains — a plain mint-then-redeem round trip — and only pays the pool fee, *losing* 135.33 USDC. So the `maxWithdraw`-based accounting under a drained Morpho Blue is the entire source of the gain.

## The call

The module measures the pool's recoverable USDC with `steakUSDC.maxWithdraw(pool)` and books anything "missing" relative to the recorded deposit as collateral that left the pool:

```solidity
// MorphoModule — collateral accounting (representative of the on-chain logic)
uint256 recoverable = steakUSDC.maxWithdraw(address(pool));     // @> capped by Morpho Blue's idle USDC right now
uint256 leftThePool = deposited + accruedInterest - recoverable; // booked as withdrawn / interest
// updatePositions() then splits `leftThePool` between the pool and the DAO commission
```

`maxWithdraw` on a MetaMorpho vault returns `min(convertToAssets(shares), availableLiquidity)`. While a flash loan holds Morpho Blue's USDC, `availableLiquidity` is ~0, so `recoverable` collapses and `leftThePool` balloons — even though the pool's steakUSDC **share balance never changed**. The 0.01 jEUR redeem exists only to trigger this re-accounting while the drain is in flight.

## Diagram

```mermaid
sequenceDiagram
    participant A as Attacker
    participant M as MorphoBlue
    participant P as JarvisPool
    participant Mod as MorphoModule
    participant S as steakUSDC
    A->>M: flash loan USDC mint amount
    A->>P: mint jEUR with the loan
    loop two nested drains
        A->>M: nested flash loan empties Morpho Blue
        A->>P: redeem 0.01 jEUR
        P->>Mod: book deposited plus interest minus maxWithdraw
        Mod->>S: maxWithdraw capped by idle USDC
        A->>P: updatePositions splits missing USDC to DAO
    end
    A->>P: liquidate the main LP
    A->>P: redeem the rest
    A->>M: repay the flash loans
```

## Fix

**Value the pool's vault position by its shares, not by `maxWithdraw`.** The MorphoModule now reads `convertToAssets(balanceOf(pool))` in the three places where it measured the pool's USDC in the vault with `maxWithdraw(pool)` for the collateral accounting: `deposit`, `withdraw` and `calculateGeneratedInterest`. Nothing else changes: no storage, no interface, no constructor.

```diff
     tokensTransferred = vaultToken.deposit(_amount, msg.sender);
 
     tokensOut =
-      vaultToken.maxWithdraw(msg.sender) -
+      vaultToken.convertToAssets(vaultToken.balanceOf(msg.sender)) -
       totalPrevDeposit -
       totalInterest;
   }
```

```diff
     tokensOut =
       totalPrevDeposit +
       totalInterest -
-      vaultToken.maxWithdraw(_pool);
+      vaultToken.convertToAssets(vaultToken.balanceOf(_pool));
   }
```

```diff
     returns (uint256 totalInterestGenerated, uint256 totalPrevDeposit)
   {
-    uint256 poolCollatBalance = _vaultToken.maxWithdraw(_poolAddress);
+    // Value the pool's position by its vault shares. maxWithdraw() is capped by the
+    // liquidity the vault can pull right now, which a flash loan can push to zero.
+    uint256 poolCollatBalance =
+      _vaultToken.convertToAssets(_vaultToken.balanceOf(_poolAddress));
 
     poolCollatBalance = _isDeposit
       ? poolCollatBalance
```

**Why it stops the exploit.** A MetaMorpho vault's `maxWithdraw(owner)` is the value of the owner's shares minus whatever the vault could not pull out of Morpho Blue at that moment. Inside a flash loan that has taken almost all of Morpho Blue's USDC it returns almost nothing, and `withdraw` books `deposit + interest - maxWithdraw(pool)` as having left the pool: on the original code a 0.01 jEUR redeem that pays out 0.010723 USDC books 8,649.102320 USDC as withdrawn. `convertToAssets(balanceOf(pool))` is the value of the pool's shares and has no liquidity term, so the same redeem, with Morpho Blue emptied in the same way, books 0.010723 USDC. No collateral is written off, `updatePositions` has no false interest to split, the main LP keeps its 8,593.169566 USDC of collateral, and the exploit's `liquidate` call reverts with `LP is overcollateralized`. The whole transaction rolls back with it and the attacker gets nothing.

**Provenance.** The fix is ours. The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133170384258371996); no post-mortem, fix commit or patched redeploy from Jarvis was found. It is written against the MorphoModule's verified source on [BaseScan](https://basescan.org/address/0x63ec2b83b5090d99f37b535c74bf6124013a0cb3#code), and the diff above is that source (the snippet under *The call* is a paraphrase of it, with its own variable names). With normal Morpho liquidity `maxWithdraw(pool)` and `convertToAssets(balanceOf(pool))` are the same number, so honest mints and redeems are booked as before. `totalTransfer`, the pool-migration path that only the pool factory can reach, still reads `maxWithdraw`: it uses only the difference between two reads made in the same call, so it is left as it is.

**Verified with Foundry.** The patched source ([patch/src/deploy/contracts/lending-module/pool/lending-modules/Morpho.sol](patch/src/deploy/contracts/lending-module/pool/lending-modules/Morpho.sol)) is compiled with the on-chain module's exact settings (solc 0.8.9, optimizer on, 200 runs; the original source reproduces the deployed bytecode) and etched over the MorphoModule at the fork block ([patch/runtime/](patch/runtime/0x63ec2b83b5090d99f37b535c74bf6124013a0cb3.hex)). The LendingManager runs the module by `delegatecall`, so the module's code is all that has to change. [test/Jarvis_patch.sol](test/Jarvis_patch.sol) runs the Playground exploit ([test/2026-12-Jarvis.sol](test/2026-12-Jarvis.sol)) against both versions. From the registry root:

```bash
bash _shared/run-poc/run_poc.sh 2026-12-Jarvis_exp -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_exploitDrainsLpCollateral` (control, original code) | PASS: the attacker gains 1,000.880589 USDC; the main LP's collateral goes from 8,593.169566 USDC to 0 |
| `test_vulnerable_dustRedeemBooksThousands` (control, original code) | PASS: with Morpho Blue emptied as in the exploit, a 0.01 jEUR redeem pays out 0.010723 USDC and books 8,649.102320 USDC as withdrawn |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `LP is overcollateralized`; the attacker gains 0; the main LP's collateral stays at 8,593.169566 USDC and the pool's booked collateral is unchanged |
| `test_patched_dustRedeemBooksWhatItPays` (same step, patched code) | PASS: the same redeem pays out 0.010723 USDC and books 0.010723 USDC |
| `test_patched_mintRedeemUnchanged` (functionality) | PASS: an honest mint of 45,142.911422 USDC gives 41,972.193229 jEUR and redeeming it returns 45,007.584259 USDC; the jEUR, the USDC and the booked collateral are identical to the original code |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" lands on the line of `withdraw()` that books the first dust redeem from the pool's shares.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-Jarvis_exp -vv
```

`testExploit` asserts the attacker nets exactly **1,000.880589 USDC** (1000880589). `testControl_NoDrainNoProfit` runs the same flash-borrow-and-mint entry without the two nested drains and asserts it loses money, isolating the `maxWithdraw`-based accounting under a drained Morpho Blue as the sole source of profit. The fork is taken **at the attack transaction** (block 70,454,311, replaying the 17 earlier txs of that block); forking at the prior block instead shifts Morpho/steakUSDC state and the profit to 1,003.147644 USDC.

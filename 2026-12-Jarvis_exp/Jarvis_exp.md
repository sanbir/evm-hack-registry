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

**Value the pool's collateral by its actual steakUSDC shares, not by the vault's instantaneous withdrawable liquidity.** The one-point change is `steakUSDC.maxWithdraw(pool)` → `steakUSDC.convertToAssets(steakUSDC.balanceOf(pool))`. `convertToAssets(balanceOf)` is the full redeemable value of the pool's shares and is independent of how much idle USDC Morpho Blue happens to hold, so a flash loan that empties Morpho Blue no longer changes the number the module reads.

```diff
-        uint256 recoverable = steakUSDC.maxWithdraw(address(pool));
+        // Full share value, independent of Morpho Blue's transient idle liquidity,
+        // so a flash loan that empties the vault cannot shrink the booked collateral.
+        uint256 recoverable = steakUSDC.convertToAssets(steakUSDC.balanceOf(address(pool)));
         uint256 leftThePool = deposited + accruedInterest - recoverable;
```

**Why it stops the exploit.** The drain depends on `recoverable` dropping while Morpho Blue is flash-emptied. `maxWithdraw` returns `min(convertToAssets(shares), availableLiquidity)`, and the nested loan forces `availableLiquidity → 0`. `convertToAssets(balanceOf)` drops the `availableLiquidity` term entirely: with the pool's share balance unchanged, `recoverable` is unchanged, `leftThePool` stays ~0, no spurious interest is booked, no LP falls below its requirement, and the round trip nets a loss exactly like the negative-control test. The intended accounting — real withdrawals and real interest, which *do* move the share balance — is preserved.

An equivalent hardening is to track collateral directly from the pool's steakUSDC share balance on every deposit/withdraw instead of inferring it from a vault read at all; using `convertToAssets(balanceOf)` is the smaller change and keeps the existing accrual shape.

> **Provenance.** The incident was flagged by [@_sikk718](https://x.com/_sikk718/status/2133170384258371996). The MorphoModule source is verified on BaseScan; no fixed redeploy was found, so the Solidity above is the recommended patch, not something the project is known to have shipped.

## How to reproduce

Offline, from this folder:

```bash
bash ../_shared/run-poc/run_poc.sh 2026-12-Jarvis_exp -vv
```

`testExploit` asserts the attacker nets exactly **1,000.880589 USDC** (1000880589). `testControl_NoDrainNoProfit` runs the same flash-borrow-and-mint entry without the two nested drains and asserts it loses money, isolating the `maxWithdraw`-based accounting under a drained Morpho Blue as the sole source of profit. The fork is taken **at the attack transaction** (block 70,454,311, replaying the 17 earlier txs of that block); forking at the prior block instead shifts Morpho/steakUSDC state and the profit to 1,003.147644 USDC.

# Covenant: With protocol fees on

> **Vulnerability classes:** vuln/locked-funds · vuln/reward-accounting
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable function is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62822-h-01-not-excluding-accruedprotocolfee-from-state-update-oper.md -->

## Root cause

With protocol fees on, a full/last redeem sets amountOut=baseTokenSupply (== the full baseSupply, since the accrued fee is never excluded), so the state update baseSupply-amountOut-protocolFees underflows and reverts for any fee>0 — the final redeemer can never withdraw and the entire 1,000,000 base supply is permanently locked (redeem DoS).

```solidity
        (amountOut,) = _computeAmountOut(calculatedState, redeemParams.aTokenAmountIn, redeemParams.zTokenAmountIn);

        // Update market state (storage). VERBATIM state-update line from the finding:
        marketState[redeemParams.marketId].baseSupply = baseSupply - amountOut - protocolFees; // @> full redeem sets amountOut=baseTokenSupply(==baseSupply, fee never excluded); subtracting protocolFees>0 underflows -> full/last redeem reverts, base supply locked
        if (protocolFees > 0) marketState[redeemParams.marketId].protocolFeeGrowth += protocolFees;
    }
```

## Why it's exploitable here

With protocol fees on, a full/last redeem sets amountOut=baseTokenSupply (== the full baseSupply, since the accrued fee is never excluded), so the state update baseSupply-amountOut-protocolFees underflows and reverts for any fee>0 — the final redeemer can never withdraw and the entire 1,000,000 base supply is permanently locked (redeem DoS).

## Attack path

```mermaid
flowchart TD
  S0["Base supply view"]
  S1["Initialize market supplies"]
  S2["Compute market state"]
  S3["Load market state"]
  S4["Compute redeem amount out"]
  H["With protocol fees on, a full/last redeem sets amountOut=baseTokenSupp"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0x8ea53755a6…`:

1. **L89** — Base supply view: Setup: view returning a market's base token supply.
2. **L99** — Initialize market supplies: Setup: seeds a market with its base, Z, and A token supplies for the test.
3. **L110** — Compute market state: Recomputes the market's current state, including the accrued `protocolFees`.
4. **L115** — Load market state: Copies the stored market state into memory for the redeem calculation.
5. **L126** — Compute redeem amount out: Computes the redeem payout; on a full/last redeem this equals the entire `baseSupply` without excluding the accrued fee.
6. **L139** — Redeem entry point: The `redeem` function that pays out `amountOut` and then updates the market's base supply.
7. **L146** — Double-subtracting fee underflows: Root cause: on a full redeem `amountOut` equals the whole `baseSupply` (fee not excluded), so subtracting `protocolFees` underflows and reverts, locking funds.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test + negative control):

```bash
cd 62822-h-01-not-excluding-accruedprotocolfee-from-state-update-oper_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm: **With protocol fees on, a full/last redeem sets amountOut=baseTokenSupply (== the full baseSupply, since the accrued fee is never excluded), **. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Remove the accrued protocol fee from baseTokenSupply before redeem uses it.** After
`_calculateMarketState` accrues the fee into `protocolFeeGrowth`, it now also subtracts it from
the in-memory `baseTokenSupply`, so everything downstream (here: the full-redeem payout) works with
the supply net of the fee. Only that function changes (plus comments); storage layout and
interface are unchanged, and the redeem state-update expression is unchanged (only its comment is updated). This is the line
Covenant shipped in `LatentSwapLogic._calculateMarketState`
([Code4rena 2025-10 Covenant code](https://github.com/code-423n4/2025-10-covenant/blob/main/src/lex/latentswap/libraries/LatentSwapLogic.sol#L865-L870)).

```diff
     /// @dev Minimal faithful reconstruction of the fee accrual in _calculateMarketState.
-    ///      Fee is added to protocolFeeGrowth but is NOT excluded from the
-    ///      baseTokenSupply value used by downstream operations (the root cause).
+    ///      Fee is added to protocolFeeGrowth and excluded from the
+    ///      baseTokenSupply value used by downstream operations.
     function _calculateMarketState(uint256 marketId)
         internal
         view
@@
         // Accrue fee based on baseTokenSupply.
         protocolFees = (marketStateMem.baseTokenSupply * protocolFeeRate) / FEE_DENOM;
         marketStateMem.protocolFeeGrowth += protocolFees;
-        // ROOT CAUSE: accrued protocolFees is NOT excluded from baseTokenSupply here,
-        //    so downstream operations use the fee-inclusive (full) baseTokenSupply.
+        // FIX: remove the accrued fee from baseTokenSupply for all calculations going forward.
+        marketStateMem.baseTokenSupply -= protocolFees;
     }
```

**Why it stops the exploit.** The lock needs the full redeem to pay out the whole
`baseTokenSupply` (1,000,000) and then subtract the 10,000 fee again from a base supply of
1,000,000, which underflows. With the fix the full-redeem branch pays
`baseTokenSupply = 1,000,000 - 10,000 = 990,000`, so the state update is
`1,000,000 - 990,000 - 10,000 = 0`: the last redeemer is paid and the market is emptied. The PoC's
`run()` requires the full redeem to revert; it no longer does, so `run()` reverts with
`full redeem must underflow-revert when fees are on` and no LOCKED-BASE is marked at the sink.

**Provenance.** Pashov Audit Group recommended decreasing `baseTokenSupply` by the calculated fee
before using it in later operations and marks H-01 _Resolved_ (fixes review commit `a4521cd` in
the private `covenant-labs/covenant-core` repository). Covenant's code as later published for the
Code4rena audit does exactly that: `marketState.baseTokenSupply -= vars.fee; // remove fee from
baseTokenSupply for all calculations going fwd`. The patch applies that line to this PoC's reduced
`_calculateMarketState`. Covenant additionally caps the fee at 12.5% of `baseTokenSupply` and
subtracts in an `unchecked` block; this model sets the fee rate directly, so the subtraction stays
checked. The PoC models only the full-redeem underflow, not the finding's eTWAP and
`maxDebtValue` sub-issues, which the same line also addresses in the real code.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62822-h-01-not-excluding-accruedprotocolfee-from-state-update-oper.sol](patch/src/test/62822-h-01-not-excluding-accruedprotocolfee-from-state-update-oper.sol);
[test/62822-h-01-not-excluding-accruedprotocolfee-from-state-update-oper_patch.sol](test/62822-h-01-not-excluding-accruedprotocolfee-from-state-update-oper_patch.sol)
runs the same `Exploit` against it.

```bash
cd 62822-h-01-not-excluding-accruedprotocolfee-from-state-update-oper_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_fullRedeemUnderflows_baseSupplyLocked` (control, original code) | PASS: full redeem reverts, 1,000,000 base supply stays locked and is marked at the sink |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with its own check, nothing marked; the same full redeem then pays 990,000 and leaves base supply 0 |
| `test_patched_fullRedeemPaysSupplyNetOfFee` (functionality) | PASS: for fee rates 0, 1, 100 and 1,250 bp the full redeem pays `baseSupply - fee` and empties the market |
| `test_patched_partialRedeemAccruesFeeOnce` (functionality) | PASS: a partial redeem takes the 10,000 fee out of the base supply exactly once |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" stops on the line that removes the 10,000 fee
from `baseTokenSupply` before the full-redeem payout is computed.

# Gains Network: holding-fee accounting under-collects for the vault

> **Vulnerability classes:** vuln/logic
>
> **Reproduction:** a faithful minimal reproduction of the vulnerable finding — the vulnerable code is reproduced **verbatim** (marked `@>`) with faithful minimal doubles; local deploy, no fork.

<!-- source-auditvault: https://github.com/pashov/audits/blob/master/team/md/GainsNetwork-security-review_2025-05-26.md -->

## Root cause

realizeHoldingFeesOnOpenTrade caps the collateral transferred to the vault to what is available (amountSentToVaultCollateral = min(holdingFeesCollateral, availableCollateralInDiamond)) but records the FULL holdingFeesCollateral into realizedTradingFeesCollateral. A 500x/1 ETH position accrues 1.5 ETH of holding fees: only 1 ETH is transferred to the vault while 1.5 ETH is recorded as realized. After the trader tops up 1 ETH and closes, getTradeAvailableCollateralInDiamond subtracts the inflated 1.5 ETH so the trader correctly receives 0.5 ETH, but the 0.5 ETH of recorded-but-never-sent fees stays stuck in the diamond and is never delivered to the vault. The vault (LPs) permanently under-collects 0.5 ETH.

```solidity
            uint128 newRealizedTradingFeesCollateral = tradeFeesData.realizedTradingFeesCollateral +
                uint128(holdingFeesCollateral); // @> VULN (this line)
```

## Why it's exploitable here

realizeHoldingFeesOnOpenTrade caps the collateral transferred to the vault to what is available (amountSentToVaultCollateral = min(holdingFeesCollateral, availableCollateralInDiamond)) but records the FULL holdingFeesCollateral into realizedTradingFeesCollateral. A 500x/1 ETH position accrues 1.5 ETH of holding fees: only 1 ETH is transferred to the vault while 1.5 ETH is recorded as realized. After the trader tops up 1 ETH and closes, getTradeAvailableCollateralInDiamond subtracts the inflated 1.5 ETH so the trader correctly receives 0.5 ETH, but the 0.5 ETH of recorded-but-never-sent fees stays stuck in the diamond and is never delivered to the vault. The vault (LPs) permanently under-collects 0.5 ETH.

## Attack path

```mermaid
flowchart TD
  S0["Setup: trade accounting struct"]
  S1["Setup: collateral token wired"]
  S2["Setup: position opened"]
  S3["Setup: holding fees accrue"]
  S4["Fees realized on the trade"]
  H["realizeHoldingFeesOnOpenTrade caps the collateral transferre"]
  S0 --> S1
  S1 --> S2
  S2 --> S3
  S3 --> S4
  S4 --> H
```

## Marked-line walkthrough (Playground)

The EVM Playground pins each step to the exact executed source line in `0xce01759b82…`:

1. **L118** — Setup: trade accounting struct: Setup: each position tracks its collateral, leverage and realized-fee accounting.
2. **L157** — Setup: collateral token wired: Setup: the trading contract is initialized with its collateral token and vault.
3. **L173** — Setup: position opened: Setup: a 500x on 1 ETH position is opened, snapshotting the holding-fee index at open time.
4. **L184** — Setup: holding fees accrue: Setup: the global holding-fee index advances, accruing 1.5 ETH of fees on the leveraged position.
5. **L206** — Fees realized on the trade: realizeHoldingFeesOnOpenTrade loads the trade to settle its accrued holding fees against the diamond's collateral.
6. **L230** — Transfer capped to available: Only min(holdingFeesCollateral, availableCollateralInDiamond) — here 1 ETH — is actually transferred to the vault.
7. **L239** — Full fee recorded despite capped send: Root cause: realizedTradingFeesCollateral records the full 1.5 ETH though only 1 ETH was sent, so 0.5 ETH the vault is owed stays stuck in the diamond.

## PoC

Registry (Foundry, local deploy — verbatim vulnerable source + harm-asserting test):

```bash
cd 58128-h-01-holding-fees-accounting-discrepancy-when-collateral-is_exp
forge test -vvv
```

The browser Playground replays the same synthetic opcode-for-opcode and measures the harm. Both gates are green (registry `forge test` PASS + Playground `_verify-poc` **VERDICT: PASS**).

## Fix

**Track the holding fees the vault did not receive and send them on close.** `realizeHoldingFeesOnOpenTrade` still records the full fee as realized (the trader owes it, and `getTradeAvailableCollateralInDiamond` needs it to compute the trader's share), but it now also stores the part it could not send. `closeTrade` sends that part to the vault out of the collateral the diamond holds for the trade, before paying the trader. The only new state is one mapping declared after the existing state variables; the available-collateral formula and the external interface are unchanged.

```diff
         returnedToTrader = getTradeAvailableCollateralInDiamond(trade);
+        _sendUnsentHoldingFeesToVault(trade, returnedToTrader); // FIX: deliver the fees recorded as realized but never sent
         trades[msg.sender][_index].collateralAmount = 0;
         s.token.transfer(msg.sender, returnedToTrader);
     }
 ...
             uint128 newRealizedTradingFeesCollateral = tradeFeesData.realizedTradingFeesCollateral +
-                uint128(holdingFeesCollateral); // @> VULN: records the FULL holdingFeesCollateral as realized even though only the capped amountSentToVaultCollateral was transferred to the vault -> vault under-collects (holdingFeesCollateral - amountSentToVaultCollateral)
+                uint128(holdingFeesCollateral); // the FULL fee is still recorded as realized (the trader owes it); the unsent part is tracked below
             tradeFeesData.realizedTradingFeesCollateral = newRealizedTradingFeesCollateral;
+            unsentHoldingFeesCollateral[_trader][_index] += holdingFeesCollateral - amountSentToVaultCollateral; // FIX: remember what the vault did not receive
 ...
+    // FIX: holding fees recorded as realized but not sent to the vault, because the trade had
+    // less collateral in the diamond than the fees when they were realized (appended state).
+    mapping(address => mapping(uint32 => uint256)) internal unsentHoldingFeesCollateral;
+
+    /// @notice FIX: on close, send the vault the unsent holding fees that the diamond now
+    ///         holds for this trade (e.g. collateral the trader added after the realization).
+    function _sendUnsentHoldingFeesToVault(ITradingStorage.Trade memory _trade, uint256 _returnedToTrader) internal {
+        uint256 unsentFeesCollateral = unsentHoldingFeesCollateral[_trade.user][_trade.index];
+        if (unsentFeesCollateral == 0) return;
+        unsentHoldingFeesCollateral[_trade.user][_trade.index] = 0;
+
+        // collateral the diamond holds for the trade = collateral - fees actually sent - negative pnl
+        TradeFeesData memory tradeFeesData = _tradeFeesData[_trade.user][_trade.index];
+        int256 heldInDiamondRaw = int256(uint256(_trade.collateralAmount)) -
+            int256(uint256(tradeFeesData.realizedTradingFeesCollateral) - unsentFeesCollateral) -
+            int256(uint256(tradeFeesData.manuallyRealizedNegativePnlCollateral));
+
+        // what is held beyond the trader's share goes to the vault (never more than the unsent fees)
+        if (heldInDiamondRaw > int256(_returnedToTrader))
+            TradingCommonUtils.transferFeeToVault(_trade.collateralIndex, uint256(heldInDiamondRaw) - _returnedToTrader, _trade.user);
     }
```

**Why it stops the exploit.** The loss comes from the 0.5 ETH that is recorded as realized but was never sent: after the 1 ETH top-up the diamond holds 1 ETH for the trade, the trader's share is 2 - 1.5 = 0.5 ETH, and the other 0.5 ETH had no path to the vault. With the fix, realization remembers the 0.5 ETH, and on close the diamond's 1 ETH for the trade splits into 0.5 ETH for the vault and 0.5 ETH for the trader. The vault ends with the full 1.5 ETH and the diamond with 0, so the run's check that the shortfall is stuck in the diamond (`require(stuckInDiamond == shortfall)`) reverts with `stuck funds != vault shortfall` and no loss is marked. The amount sent on close is capped by what the diamond holds for this trade, so a trade that never gets more collateral sends nothing extra and other traders' collateral is never used.

**Provenance.** Pashov Audit Group's recommendation for H-01: when the trade is closed, check for unsent fees and send them to the vault if there is enough collateral. The report names a fixes-review commit in Gains Network's private `gTrade-contracts` repository, and the library that implements `realizeHoldingFeesOnOpenTrade` on the live Arbitrum diamond is not verified, so the code Gains shipped could not be checked; the patch implements the recommendation in this PoC's contract.

**Verified with Foundry.** The patched copy of the PoC's contracts is [patch/src/test/58128-h-01-holding-fees-accounting-discrepancy-when-collateral-is.sol](patch/src/test/58128-h-01-holding-fees-accounting-discrepancy-when-collateral-is.sol); [test/58128-h-01-holding-fees-accounting-discrepancy-when-collateral-is_patch.sol](test/58128-h-01-holding-fees-accounting-discrepancy-when-collateral-is_patch.sol) runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_holdingFeeDiscrepancy_vaultUnderCollects` (control, original code) | PASS: 1.5 ETH recorded, 1 ETH sent to the vault, 0.5 ETH stuck in the diamond, trader refund 0.5 ETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `stuck funds != vault shortfall`, 0 marked as lost; the same calls replayed: vault receives 1.5 ETH, 0 left in the diamond, trader refund 0.5 ETH |
| `test_patched_ordinaryFeesAndCloseUnchanged` (functionality) | PASS: 0.1 ETH fee on a 1 ETH trade goes to the vault, close returns 0.9 ETH, nothing extra sent |
| `test_patched_unsentFeesNeverTakenFromOtherTrades` (functionality) | PASS: fees above the collateral with no top-up: vault keeps 1 ETH, the closing trader gets 0, another trader's 2 ETH stays untouched and is fully returned |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the transfer in `_sendUnsentHoldingFeesToVault` that sends the missing 0.5 ETH to the vault when the trade is closed.

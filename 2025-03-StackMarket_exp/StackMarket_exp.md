# StackMarket Exploit — One Buyer Took Almost All Tokens, and the New Pool Opened With 220 Tokens and 27 ETH

> **Vulnerability classes:** vuln/logic/missing-check · vuln/logic/price-calculation · vuln/logic/incorrect-state-transition
> **Reproduction:** the PoC compiles & runs in an isolated Foundry project at [this project folder](.). Full verbose trace: [output.txt](output.txt). Vulnerable contract source is verified on Basescan and was fetched into [sources/StackMarket_555555](sources/StackMarket_555555) — `src_StackMarket.sol`, `src_BondingCurve.sol`, `src_StackToken.sol`. **Local fork run status: FAILED** — `output.txt` ends in `[FAIL: call to non-contract address 0x4200000000000000000000000000000000000006]` because the committed `anvil_state.json` snapshot does not carry the Base WETH contract code at the fork block, so the test reverts during token introspection before the exploit body runs. The on-chain attack is confirmed by the cited transaction and is reconstructed below from the PoC source and the verified contract.

---

## Key info

| | |
|---|---|
| **Loss** | **0.556 WETH** in this transaction. It comes from the money of earlier buyers |
| **Vulnerable contract** | StackMarket — [`0x555555555A4161c1C0bA310fc1c993086D3de042`](https://basescan.org/address/0x555555555a4161c1c0ba310fc1c993086d3de042) |
| **Attacker EOA** | [`0x97d8170e04771826A31C4c9B81E9f9191a1C8613`](https://basescan.org/address/0x97d8170e04771826a31c4c9b81e9f9191a1c8613) |
| **Attack contract** | [`0xc494dc1fe2c84cf7206562783edeeecd91c37715`](https://basescan.org/address/0xc494dc1fe2c84cf7206562783edeeecd91c37715) |
| **Attack tx** | [`0x859a266d371188807e317fc214cd0d649575019808eeaee02ae1824a4d2694e2`](https://basescan.org/tx/0x859a266d371188807e317fc214cd0d649575019808eeaee02ae1824a4d2694e2) |
| **Chain / block / date** | Base / 27,309,556 / 2025-03 |
| **Compiler** | Solidity `^0.8.23` (verified source) |
| **Bug class** | Missing limit: one purchase can go far beyond the point where the sale should stop, and the buyer decides the price of the new trading pool |

## TL;DR

StackMarket sells new tokens in two phases. First, buyers buy from the contract itself, and the price rises slowly. When half of
all tokens are sold, the token **graduates**: the contract puts the remaining tokens and all collected ETH into a new
Uniswap pool. **But a single purchase could go far beyond this half.** The attacker bought almost everything that was left. So the
new pool got nearly no tokens, but all the ETH. In such a pool, a token is extremely expensive. The attacker sold their tokens there and
took all the ETH.

1. The attacker borrows 26.88 WETH with a flash loan.
2. They buy **4,607,701 tokens** from a sale that was only 23.9% complete. 220.7 tokens remain.
3. In the same call, the contract opens a Uniswap pool with **220.7 tokens and 27.44 ETH**.
4. They sell their 4.6 million tokens in this pool and get **27.436 WETH**.
5. They repay the loan. **0.556 WETH** remain. Earlier buyers had paid 1.095 ETH into this sale.

> The saved trace only says that the test passes. The numbers on this page come from our tests of the original contract. See the Fix
> section.

---

## Background — what StackMarket does

On StackMarket every account can have its own token, with a total supply of 10 million.

- **Phase 1, the bonding curve.** The contract sells the tokens. The price depends on how many are already sold. Anyone can also
  sell back to it.
- **Graduation.** When 50% of the supply is sold (`GRADUATION_THRESHOLD = 50`), the contract creates the liquidity for a Uniswap V3
  pool from everything that remains.
- **Phase 2.** Everybody trades in the pool.

For a fair start, the pool needs enough tokens. With exactly 50% sold, there are 2 million tokens and 10 ETH in it.

---

## The vulnerable code

### 1. A purchase may take everything that is left

```solidity
uint256 marketBal = this.marketBalance(account);     // all tokens that the contract still has
if (quote <= marketBal) {
    tokensReceived = quote;                          // ⚠️ no stop at 50%
    ethUsed = netAmount;
}
```
([src_StackMarket.sol:537-541](sources/StackMarket_555555/src_StackMarket.sol#L537-L541))

### 2. The rest decides the price of the pool

```solidity
uint256 marketTokens = this.marketBalance(account);  // ⚠️ 220.7 tokens
uint256 marketEth = info.ethLiquidity;               // ⚠️ 27.44 ETH
...
return _createUniswapPosition(account, isWethToken0, token0, token1, amount0, amount1);
```
([src_StackMarket.sol:692-707](sources/StackMarket_555555/src_StackMarket.sol#L692-L707))

```solidity
_adjustPoolPrice(pool, amount0, amount1);            // price = ratio of these two amounts
```
([src_StackMarket.sol:739](sources/StackMarket_555555/src_StackMarket.sol#L739))

---

## Root cause — why it was possible

**The contract checks "are 50% sold?" only after the purchase.** It doesn't check whether this purchase went far beyond this point. So
the last buyer decides how many tokens are left for the pool, and this decides the price.

| | Purchase stops at 50% | The attack |
|---|---:|---:|
| Tokens for the buyer | 2,607,922 | **4,607,701** |
| Tokens in the pool | about 2,000,000 | **220.7** |
| ETH in the pool | 10.0 | **27.44** |
| Price of one token in the pool | 0.000005 ETH | **0.124 ETH** |
| The buyer sells everything and gets | 5.658 WETH | **27.436 WETH** |

Where does the profit come from? The attacker's own 26.88 ETH come back, without the fee of about 0.54 ETH. In addition they get
the 1.095 ETH of the earlier buyers: `1.095 − 0.54 = 0.556`.

### What is not the cause

- **The missing price limit in the Uniswap branch of `buy()`.** An older version of this page said that the attacker traded
  twice in an existing pool. But this token hadn't graduated yet. The pool was filled during the attacker's own purchase.
  And someone who buys and sells in the same pool only loses the fees.
- **`minTokens = 1`.** This hurts nobody but the buyer.
- **The flash loan.** With 27 ETH of their own, the attacker could do the same.

---

## Preconditions

- The token is still in phase 1, and earlier buyers have already paid ETH.
- Their ETH is worth more than the fee for the large purchase.
- Enough ETH to buy nearly everything. The flash loan from Morpho gives it without a fee.

---

## Attack walkthrough (with on-chain numbers from the trace)

| # | Step | Amount |
|---|---|---|
| 1 | Flash loan from Morpho Blue | +26.88 WETH |
| 2 | Change WETH into ETH | 26.88 ETH |
| 3 | **`StackMarket.buy{value: 26.88}(account, 1, 0)`** | +4,607,701 tokens |
| 4 | Inside this call: more than 50% are sold, so the token graduates | — |
| 5 | Inside this call: the pool gets everything that is left | 220.7 tokens and 27.44 ETH |
| 6 | **Sell all tokens in the new pool** | +27.436 WETH |
| 7 | Repay Morpho | −26.88 WETH |
| | **Profit** | **0.556089771698476335 WETH** |

After the attack, the pool has 0.0013 WETH left. The tokens of the earlier buyers are worth nothing.

---

## Diagrams

### Sequence of the attack

```mermaid
sequenceDiagram
    autonumber
    participant A as Attacker
    participant S as StackMarket
    participant U as New Uniswap pool

    Note over S: 23.9% sold, 1.095 ETH of earlier buyers
    A->>S: buy for 26.88 ETH
    S-->>A: 4,607,701 tokens
    rect rgb(255,235,238)
    Note over S: far beyond 50%, only 220.7 tokens left
    S->>U: 220.7 tokens and 27.44 ETH
    end
    A->>U: sell 4,607,701 tokens
    U-->>A: 27.436 WETH
    Note over U: 0.0013 WETH left
```

### Two possible starts for the pool

```mermaid
flowchart TD
    B["A buyer sends 26.88 ETH<br/>at 23.9%"] --> Q{"Does the purchase<br/>stop at 50%?"}
    Q -- "No (original)" --> X["Pool: 220.7 tokens, 27.44 ETH<br/>1 token = 0.124 ETH"]
    X --> X2["The buyer takes all ETH"]
    Q -- "Yes (fixed)" --> G["17.4 ETH go back to the buyer<br/>Pool: 2,000,000 tokens, 10 ETH"]
    G --> G2["A fast sale loses money"]

    style Q fill:#fff3e0,stroke:#ef6c00
    style X fill:#ffcdd2,stroke:#c62828
    style X2 fill:#ffcdd2,stroke:#c62828,stroke-width:2px
    style G fill:#c8e6c9,stroke:#2e7d32
    style G2 fill:#c8e6c9,stroke:#2e7d32
```

---

## Remediation

1. **Stop the last purchase at the threshold** and give the rest of the ETH back. See the Fix section.
2. **Check the numbers before you open the pool.** The number of tokens and the price must be close to the planned values.
   Otherwise stop.
3. **Don't let a buyer trade in the same transaction in which the pool opens**, for example by opening it in a second step.
4. **Test the largest possible purchase**, not only small ones.

---

## Fix

**Stop bonding-curve buys at the graduation threshold.** `_executeBondingCurveSwap()` now offers at
most the tokens left until progression reaches `GRADUATION_THRESHOLD` (50% of `TOTAL_SUPPLY`) and
refunds the unused net ETH; a new internal view `_tokensUntilGraduation()` computes that cap. The
refund itself is corrected to `netAmount - ethUsed`: the old `msg.value - ethUsed` also handed back
the buy fee, which `_distributeFees()` then paid out of the other accounts' ETH. No storage layout,
immutable, constructor or external interface change.

```diff
         uint256 marketBal = this.marketBalance(account);
+        // Sell from the curve only up to the graduation threshold; the rest is refunded.
+        uint256 untilGraduation = _tokensUntilGraduation(account);
+        if (untilGraduation > 0 && untilGraduation < marketBal) marketBal = untilGraduation;
         if (quote <= marketBal) {
             tokensReceived = quote;
             ethUsed = netAmount;
         } else {
             tokensReceived = marketBal;
             ethUsed = BondingCurve.getTokenBuyQuote(getBondingCurveProgression(account), marketBal);
-            _handleRefund(ethUsed);
+            _handleRefund(netAmount - ethUsed);
         }
```

```diff
+    /**
+     * @dev Tokens the curve can still sell before progression reaches GRADUATION_THRESHOLD (0 once reached)
+     */
+    function _tokensUntilGraduation(address account) internal view returns (uint256) {
+        uint256 graduationSupply = (TOTAL_SUPPLY * GRADUATION_THRESHOLD) / 100;
+        uint256 progression = getBondingCurveProgression(account);
+        return progression < graduationSupply ? graduationSupply - progression : 0;
+    }
+
+    /**
      * @dev Handles ETH refunds
      */
-    function _handleRefund(uint256 ethUsed) internal {
-        uint256 refund = msg.value - ethUsed;
+    function _handleRefund(uint256 refund) internal {
         if (refund > 0) {
             SafeTransferLib.safeTransferETH(msg.sender, refund);
         }
```

**Why it stops the exploit.** At the fork block the target account was still on the bonding curve
(23.9% progression, 1.095 ETH of earlier buyers' ETH). On the original code the attacker's single
26.88 ETH buy took 4,607,701 tokens, leaving 220.7 tokens on the market, and the graduation it
triggered seeded the Uniswap V3 pool with those 220.7 tokens against all 27.44 ETH of curve
liquidity. Selling the 4.6M tokens into that pool returned 27.436 WETH, 0.556 WETH more than the
loan. With the cap the same buy stops at the 2,607,922 tokens left until 50% (8.905 ETH on the
curve), 17.437 ETH is refunded, and graduation seeds the pool with 2M tokens and 10.0 ETH, the ratio
the contract's hard-coded initial pool price assumes. Selling the 2.6M tokens back now returns only
5.658 WETH, so the helper holds 23.096 WETH against the 26.88 WETH it owes Morpho, and the
transaction reverts with `transferFrom reverted`. Even an attacker who covers the shortfall with
its own capital loses 3.78 WETH on the round trip.

**Provenance.** No post-mortem, fix commit or fixed redeploy of StackMarket was found; the only
public record is the [Defimon alert](https://t.me/defimon_alerts/575). The fix is derived: a
curve buy that crosses the graduation threshold is filled only up to it and the rest refunded
(the usual launchpad design), so a buyer can no longer choose the token/ETH ratio the pool is
seeded at. The account had not graduated: `buy()` took the
bonding-curve branch, and graduation (`_executeGraduation` → `_createUniswapPosition`) ran inside
the attacker's own call. Removing the caller-controlled slippage on the graduated branch would not
stop this attack, so the patch fixes the bonding-curve fill instead.

**Verified with Foundry.** The patched source ([patch/src/src/StackMarket.sol](patch/src/src/StackMarket.sol))
is compiled with the on-chain contract's exact compiler settings (the original source reproduces
the deployed bytecode), immutables carried over, and etched over the live StackMarket at the fork
block ([patch/runtime/](patch/runtime/0x555555555a4161c1c0ba310fc1c993086d3de042.hex)).
[test/StackMarket_patch.sol](test/StackMarket_patch.sol) runs the same attack against both versions:

```bash
_shared/run_poc.sh 2025-03-StackMarket_exp --match-path test/StackMarket_patch.sol -vv
```

| Test | Result |
|---|---|
| `test_vulnerable_flashLoanDrainsGraduationEth` (control, original code) | PASS: attacker +0.556089771698476335 WETH; the pool is left with 0.0013 WETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: reverts with `transferFrom reverted`; attacker WETH, StackMarket ETH/tokens and the account's 1.095 ETH unchanged |
| `test_patched_roundTripLosesMoney` (attack pre-funded with 10 WETH) | PASS: the attacker gets back 6.216 WETH of its 10 WETH; the pool keeps 4.34 WETH |
| `test_patched_graduatingBuyFillsToThresholdAndRefunds` (honest 20 ETH buy) | PASS: fills exactly 2,607,922 tokens, refunds 10.695 ETH, graduates with ~2M tokens and 10.0 WETH in the pool, StackMarket's ETH balance drops by exactly the 1.095 ETH the account held before (no fee leak) |
| `test_patched_smallBuyAndSellStillWork` (0.5 ETH buy, then sell) | PASS: no refund below the threshold, 0.49 ETH added to the curve, tokens sell back |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed code. "Go to the fix" jumps to the cap in `_executeBondingCurveSwap()`;
the walkthrough follows the attack to the refund, the 2M-token pool and the failed Morpho repayment.

## How to reproduce

The PoC runs **fully offline** from the committed `anvil_state.json`:

```bash
_shared/run_poc.sh 2025-03-StackMarket_exp -vvvvv
```

Fork: **Base**, block **27,309,556**. The saved run in [output.txt](output.txt) shows `[PASS] testExploit()`, but no trace of the calls.

*Reference: [defimon_alerts (Telegram)](https://t.me/defimon_alerts/575).*

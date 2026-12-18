# GMX Synthetics — decrease orders ignore the user's slippage floor

> **Vulnerability classes:** vuln/defi/slippage · vuln/defi/sandwich-attack · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh.md -->
<!-- date: 2023-02 -->

## Key info

| | |
|---|---|
| **Protocol** | GMX Synthetics |
| **Finding** | Sherlock 2023-02-gmx H-9, AuditVault 18635 |
| **Vulnerable code** | `DecreasePositionCollateralUtils.swapProfitToCollateralToken` and `swapWithdrawnCollateralToPnlToken` |
| **Harm** | Trader receives 248.74 instead of at least 900 on both decrease swaps; searcher extracts 750.63 of each token |
| **Chain** | local synthetic |

## TL;DR

A decrease order stores the trader's `minOutputAmount`. Both internal swaps that turn PnL into collateral, or withdrawn collateral into the PnL token, call the swap handler with `minOutputAmount` hardcoded to `0`. `DecreaseOrderUtils.processOrder` then pays the returned amounts and never compares them to the floor on the order. After a searcher moves a 99,000/99,000 pool, each 1,000-token swap that fairly quotes 990 fills at 248.74. The trader set the floor at 900. Both received amounts are below it. The control passes 900 into the same sandwiched swap and reverts `InsufficientOutputAmount`.

## The vulnerable code

The audited calls, reduced, with the blamed literal kept:

```solidity
// @> VULN: profit-to-collateral decrease swap ignores the user's minOutputAmount
amountOut = poolA.swapExactIn(address(pnl), amountIn, 0, address(this)); // minOutputAmount
```

```solidity
// @> VULN: collateral-to-pnl decrease swap ignores the user's minOutputAmount
amountOut = poolB.swapExactIn(address(col), amountIn, 0, address(this)); // minOutputAmount
```

`executeDecrease` writes `order.minOutputAmount` into `ignoredMin` and then transfers `paid` to the trader. It does not `require(paid >= order.minOutputAmount)`.

In the audited tree those zeros sit in the `SwapParams` literal:

```solidity
0, // minOutputAmount
```

`DecreaseOrderUtils.processOrder` in that tree transfers `outputAmount` and, when present, `secondaryOutputAmount` with no check against `order.minOutputAmount()`. A later swap along `swapPath` does pass the floor, but a revert there is caught and the original output is still paid out.

The control is the check the report asked for, applied on the swap itself: forward the order's floor, and revert when the quote is short.

```solidity
paid = poolA.swapExactIn(address(pnl), amountIn, minOutputAmount, address(this));
require(paid >= minOutputAmount, "InsufficientOutputAmount");
```

## Root cause

The user's floor is an input to order creation and a field on the order. The two decrease collateral swaps replace it with zero, so the pool's `amountOut >= minOut` check cannot fail for any positive quote. The caller that pays the trader does not put the check back. Any price the swap returns is a successful fill.

## Preconditions

Two constant-product pools, each seeded 99,000 USDC and 99,000 WETH. The trader's decrease sells 1,000 of one token into a pool. Fair output is 990. The order's `minOutputAmount` is 900. The searcher sells 99,000 of the same token in first, which cuts the output reserve in half. No timestamp change and no oracle. The keeper then calls `executeDecrease`.

## Attack walkthrough

1. Record the floor, 900, and the fair profit quote, 990. 990 is above 900. See [output.txt](output.txt) lines 9–10.
2. The searcher sells 99,000 WETH into the profit pool. Collateral reserves drop from 99,000 to 49,500.
3. `swapProfitToCollateralToken` passes `0` as `minOutputAmount` and swaps the trader's 1,000 WETH. The pool returns 248.743718592964824120 USDC. The handler pays that to the trader. See [output.txt](output.txt) line 11.
4. The searcher buys the WETH back. The round trip leaves 750.629722921914357682 WETH more than it started with.
5. The same sequence runs the other way on the second pool. Fair quote 990 WETH, floor 900, fill 248.743718592964824120 WETH. See [output.txt](output.txt) lines 12–13.
6. The searcher's collateral round trip leaves the same 750.629722921914357682 USDC. See [output.txt](output.txt) lines 14–15.

The control sandwiches the profit pool the same way, quotes 248.74, which is below 900, and calls the fixed handler with `minOutputAmount` 900. The pool reverts `InsufficientOutputAmount`. The trader is not paid.

## Diagrams

```mermaid
flowchart TD
    A["Trader sets minOutputAmount to 900"] --> B["Fair quote on a 99000 by 99000 pool is 990"]
    B --> C["Searcher sells 99000 of the input token"]
    C --> D["Decrease swap passes 0 as minOutputAmount"]
    D --> E["Pool fills 248.74"]
    E --> F["Handler pays the trader and does not check 900"]
    F --> G["The other decrease swap also passes 0"]
    G --> H["Second fill is 248.74 against the same 900 floor"]
    H --> I["Control forwards 900 and the fill reverts"]
```

## Impact

The trader asked for at least 900 of each output token and received 248.743718592964824120 of each. That is a shortfall of 651.256281407035175880 per swap, 1,302.51 tokens across both fills. The searcher extracts 750.629722921914357682 WETH from the profit-swap sandwich and the same amount of USDC from the collateral-swap sandwich. The tokens the trader does not receive stay in the pool and are bought back by the searcher. The control on the same quote does not pay the trader at all.

## Remediation

Pass the order's `minOutputAmount` into both decrease swaps, and `require` the final output is at least that floor after the position is decreased and before the transfer. That is what the control does. The shipped GMX fix in pull 108 checks output value against `minOutputAmount` in `DecreaseOrderUtils` and reverts `InsufficientOutputAmount` when the fill is short. Treating the floor as a USD sum of both output tokens matches a decrease that can pay two tokens. This synthetic compares each swap's raw output to the same 900 floor, which is enough to show the ignored check.

## Fix

**Check the decrease output against the order's minOutputAmount before paying the trader.**
`executeDecrease` now requires the swap output to be at least `order.minOutputAmount` before the
transfer, on both the profit-to-collateral and the collateral-to-pnl path. The two internal swaps
still pass `0`, as in GMX after its fix; storage layout and interface are unchanged. This is the
check GMX shipped in `DecreaseOrderUtils`
([commit b6ce3c3](https://github.com/gmx-io/gmx-synthetics/commit/b6ce3c39537d210cc41fb4ca0d8ac571f7e165e0),
"add slippage validation for decrease orders").

```diff
         ignoredMin = order.minOutputAmount;
         if (order.swapType == 1) {
             paid = swapProfitToCollateralToken(order.amountIn);
+            require(paid >= order.minOutputAmount, "InsufficientOutputAmount"); // FIX: enforce the order's floor before paying
             require(col.transfer(order.receiver, paid), "pay col");
         } else if (order.swapType == 2) {
             paid = swapWithdrawnCollateralToPnlToken(order.amountIn);
+            require(paid >= order.minOutputAmount, "InsufficientOutputAmount"); // FIX: same check on the collateral-to-pnl output
             require(pnl.transfer(order.receiver, paid), "pay pnl");
         } else {
             revert("swap type");
```

**Why it stops the exploit.** The searcher still dumps 99,000 WETH and the profit swap still
returns 248.743718592964824120 USDC. The handler no longer pays that out: 248.74 is below the
trader's 900 floor, so `executeDecrease` reverts `InsufficientOutputAmount`. The revert unwinds
the whole run, the front-run included. The trader is not paid a short fill, the handler keeps its
1,000 WETH and 1,000 USDC, and the searcher ends with its starting 99,000 WETH and 99,000 USDC.
A sandwiched collateral-to-pnl decrease reverts the same way. Unsandwiched decreases still fill
at 990.

**Provenance.** The Sherlock sponsor replied "Fix in gmx-synthetics pull 108". That pull number
now opens an unrelated 2025 config PR, so the fix was found in the history of
`contracts/order/DecreaseOrderUtils.sol`: commit b6ce3c3 adds `_validateOutputAmount`, which
reverts `InsufficientOutputAmount` when the decrease output is below `order.minOutputAmount`,
before `transferOut`. GMX did not forward the floor into the internal swaps; follow-up commit
[6ec3252](https://github.com/gmx-io/gmx-synthetics/commit/6ec3252dd072cc974d89394b0b54740edfc759c7)
sets the swap-path swap back to `0` and relies on the post-swap check. So the Remediation section
above is right that GMX checks in `DecreaseOrderUtils`, but the shipped fix does not also pass the
floor into the swaps. GMX values the output in USD with the oracle, because a decrease can pay two
tokens and the floor is a USD value for decrease orders. This synthetic has no oracle and one
output token per order, so the patch compares the raw output to the floor.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh.sol](patch/src/test/18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh.sol);
[test/18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh_patch.sol](test/18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh_patch.sol)
runs the same `Exploit` against it.

```bash
cd 18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_decrease_fill_is_worse_than_user_minimum_both_amounts` (control, original code) | PASS: both fills 248.74 against the 900 floor; searcher keeps 750.63 WETH and 750.63 USDC |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts `InsufficientOutputAmount`; trader holds 0 of either token, handler keeps 1,000 WETH and 1,000 USDC, searcher balances and pool reserves unchanged |
| `test_patched_collateralSwapBelowFloorReverts` (second site) | PASS: sandwiched collateral quote 248.74 WETH, the decrease reverts `InsufficientOutputAmount` |
| `test_patched_unsandwichedDecreasesPayTrader` (functionality) | PASS: both decreases pay the fair 990; a floor equal to the quote fills, one wei above reverts |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed handler. "Go to the fix" stops on the floor check that rejects the
248.74 USDC fill.

## How to reproduce

```bash
cd 18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh.md
- Sherlock issue: https://github.com/sherlock-audit/2023-02-gmx-judging/issues/138
- Profit swap with `minOutputAmount` 0: https://github.com/sherlock-audit/2023-02-gmx/blob/main/gmx-synthetics/contracts/position/DecreasePositionCollateralUtils.sol#L425-L438
- Collateral swap with `minOutputAmount` 0: https://github.com/sherlock-audit/2023-02-gmx/blob/main/gmx-synthetics/contracts/position/DecreasePositionCollateralUtils.sol#L383-L396
- Caller pays outputs without checking the floor: https://github.com/sherlock-audit/2023-02-gmx/blob/main/gmx-synthetics/contracts/order/DecreaseOrderUtils.sol#L38-L70
- Order field: https://github.com/sherlock-audit/2023-02-gmx/blob/main/gmx-synthetics/contracts/order/Order.sol#L92-L103
- Fix: https://github.com/gmx-io/gmx-synthetics/pull/108
- Synthetic: [test/18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh.sol](test/18635-h-9-user-supplied-slippage-for-decrease-orders-is-ignored-sh.sol)

# Liquorice: reBalance calls quoteExactInput and the supplied WETH is taken

> **Vulnerability classes:** `vuln/access-control/missing-auth`

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft.md -->
<!-- date: 2024-10 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 5 WETH of supplied liquidity leaves the pool and ends with the caller |
| **Vulnerable contract** | `LendingPool.reBalance` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-10 |
| **Compiler** | solc 0.8.27, cancun |
| **Bug class** | `_swapData` is an unrestricted call into `UniswapIntegration` |

## TL;DR

`reBalance` transfers the pool's WETH to `UniswapIntegration` and then `call`s whatever `_swapData` the caller supplies. `quoteExactInput` returns 0, `abi.decode` accepts that 0, and nothing is swapped back. A following `swap` on the integration sends the stuck 5 WETH to the attacker. The pool and the integration both end at 0.

## The vulnerable code

```solidity
weth.transfer(address(uni), amount);
(bool ok, bytes memory result) = address(uni).call(_swapData); // @> VULN: _swapData can call any UniswapIntegration function, not only swap()
require(ok, "call");
decodedOut = abi.decode(result, (uint256));
```

```diff
- (bool ok, bytes memory result) = address(uni).call(_swapData);
+ (bool ok, bytes memory result) = address(uni).call(
+     abi.encodeWithSelector(uni.swap.selector, tokenIn, address(this), amount)
+ );
```

## Root cause

The intended callee is `swap`. The parameter is raw calldata, so `quoteExactInput` is a valid target. Its `uint256` return decodes as the expected amount-out and happens to be 0, which the pool does not reject. There is also no `minAmount` check. The tokens were transferred before the call, so a 0 result leaves them in the integration, where `swap` is permissionless.

## Preconditions

- The lending pool holds 5 WETH of supplier liquidity.
- `UniswapIntegration.quoteExactInput` returns 0.
- `swap` transfers whatever token balance the integration holds.

## Attack walkthrough

1. 5 WETH sits in the pool.
2. The attacker calls `reBalance` with `quoteExactInput` selector data.
3. The pool transfers 5 WETH to the integration.
4. The arbitrary call returns 0. The pool decodes 0 and does not pull tokens back.
5. The attacker calls `swap` and receives the 5 WETH.
6. Pool and integration balances are 0.

## Diagrams

```mermaid
flowchart TD
    A["Pool holds 5 WETH of supplied liquidity"] --> B["reBalance is called with quoteExactInput calldata"]
    B --> C["5 WETH is transferred to UniswapIntegration"]
    C --> D["VULN call returns 0 and the pool decodes 0"]
    D --> E["swap sends the stuck WETH to the attacker"]
    E --> F["Pool and integration both hold 0"]
```

## Impact

Suppliers lose 5 WETH. The attacker holds the full amount. A hard-coded `swap` call, with a minimum amount out, would not leave the tokens sitting in the integration.

## Fix

**Hard-code the swap() call in reBalance and check what comes back.** `reBalance` drops the
caller-supplied `_swapData`, calls `uni.swap()` itself with the pool as the recipient, counts the
tokens that actually arrived, and checks them against a new `minAmountOut` slippage floor. This
is MixBytes' recommendation for the finding. Storage layout and the rest of the contracts are
unchanged; `reBalance`'s last parameter changes from `bytes _swapData` to `uint256 minAmountOut`.

```diff
     function reBalance(
         address tokenIn,
-        address,
+        address tokenOut,
         address,
         uint256 amount,
         bool,
-        bytes calldata _swapData
+        uint256 minAmountOut // FIX: a slippage floor replaces the caller-supplied _swapData
     ) external {
         weth.transfer(address(uni), amount);
-        (bool ok, bytes memory result) = address(uni).call(_swapData); // @> VULN: _swapData can call any UniswapIntegration function, not only swap()
-        // FIX: (bool ok, bytes memory result) = address(uni).call(abi.encodeWithSelector(uni.swap.selector, tokenIn, address(this), amount));
-        require(ok, "call");
-        decodedOut = abi.decode(result, (uint256));
+        uint256 balanceBefore = Token(tokenOut).balanceOf(address(this));
+        uni.swap(tokenOut, address(this), amount); // FIX: hard-coded swap(); its output is paid to the pool
+        decodedOut = Token(tokenOut).balanceOf(address(this)) - balanceBefore; // FIX: count what arrived, not a decoded return word
+        require(decodedOut >= minAmountOut, "slippage");
         tokenIn;
     }
```

The patched copy of the PoC's `Exploit` still sends the same `reBalance(..., bytes)` calldata. It
goes through a one-function interface, because the patched pool no longer declares that function:

```diff
-        pool.reBalance(address(weth), address(weth), address(this), supplyAmount, false, data);
+        ILendingPoolV0(address(pool)).reBalance(address(weth), address(weth), address(this), supplyAmount, false, data);
```

**Why it stops the exploit.** The attack needs `reBalance` to send the pool's WETH to the
integration and then run a call that returns a harmless-looking 0 without swapping anything back.
With the fix the caller cannot pick the call: the old `quoteExactInput` calldata matches no
function, so `reBalance` reverts before any WETH moves and `run()` reverts with it. The pool keeps
its 5 WETH and the attacker gets nothing. Calling the new `reBalance` does not help either:
`swap()` always pays the pool, so the integration holds nothing afterwards and a direct `swap()`
call reverts with `bal`.

**Provenance.** MixBytes recommended removing `_swapData` and hard-coding the call to `swap()`,
validating the swap result, and adding a `minAmount` check
([report, Critical 4](https://github.com/mixbytes/audits_public/blob/master/Liquorice/README.md#4-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft)).
The report marks the finding Fixed in Liquorice commit `6100e3f`, but the Liquorice-HQ/contracts
repository is not public, so the shipped code could not be checked; the patch follows the
recommendation. This PoC's `swap()` returns nothing, so the amount out is measured as the pool's
balance change rather than a decoded return value. The `FIX:` comment in the original PoC file
(re-encode a `swap` call and keep `abi.decode`) was not used: `swap()` returns no data, so that
`abi.decode` would revert on every honest call.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft.sol](patch/src/test/49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft.sol);
[test/49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft_patch.sol](test/49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_quote_call_then_swap_steals_weth` (control, original code) | PASS: attacker ends with 5 WETH, pool and integration at 0, decoded amount out 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; pool keeps its 5 WETH, attacker and integration at 0 |
| `test_patched_rebalanceLeavesNothingInIntegration` | PASS: an outside caller's `reBalance` of 5 WETH returns the 5 to the pool; a direct `swap()` then reverts with `bal` |
| `test_patched_rebalanceSwapsWithSlippageFloor` | PASS: 5 WETH in, 5 DAI back to the pool, `decodedOut` 5e18; a 6e18 floor reverts with `slippage` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the `reBalance` call, which now
reverts before any WETH leaves the pool.

## How to reproduce

```bash
cd 49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft.md
- MixBytes Liquorice report: https://github.com/mixbytes/audits_public/blob/master/Liquorice/README.md
- Audited `LendingPool.reBalance`: https://github.com/Liquorice-HQ/contracts/blob/a5b4c6a56df589b8ea4f6c7b8cb028b1723ad479/src/contracts/LendingPool.sol#L229

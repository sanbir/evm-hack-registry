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

**Hard-code the swap() call in reBalance, reject caller calldata and let only the pool call swap().**
`reBalance` no longer forwards the caller-supplied `_swapData`: it reverts when `_swapData` is not
empty, calls `uni.swap()` itself with the pool as the recipient, counts the tokens that actually
arrived and reverts when none did. `UniswapIntegration.swap()` now accepts calls only from its
LendingPool, which binds itself once from its constructor through a new `setPool`. `reBalance`
keeps its signature (its second parameter is now named `tokenOut` and used as the swap's output
token); the integration gains one state variable (`pool`). Nothing else changes.

```diff
 contract UniswapIntegration {
+    address public pool; // FIX: the LendingPool, the only caller allowed to swap
+
+    function setPool(address pool_) external {
+        require(pool == address(0), "pool set"); // FIX: set once, by the LendingPool constructor
+        pool = pool_;
+    }
+
     function quoteExactInput(address, address, uint256, address) external pure returns (uint256) {
         return 0;
     }
 
     function swap(address token, address recipient, uint256 amount) external {
+        require(msg.sender == pool, "only pool"); // FIX: no outside caller can pay out tokens the integration holds
         Token(token).transfer(recipient, amount);
     }
 }
```

```diff
     constructor(Token weth_, UniswapIntegration uni_) {
         weth = weth_;
         uni = uni_;
+        uni_.setPool(address(this)); // FIX: bind the integration to this pool
     }
 
     function reBalance(
         address tokenIn,
+        address tokenOut,
         address,
-        address,
         uint256 amount,
         bool,
         bytes calldata _swapData
     ) external {
+        require(_swapData.length == 0, "swap data not accepted"); // FIX: the pool no longer forwards caller calldata to the integration
         weth.transfer(address(uni), amount);
-        (bool ok, bytes memory result) = address(uni).call(_swapData); // @> VULN: _swapData can call any UniswapIntegration function, not only swap()
-        // FIX: (bool ok, bytes memory result) = address(uni).call(abi.encodeWithSelector(uni.swap.selector, tokenIn, address(this), amount));
-        require(ok, "call");
-        decodedOut = abi.decode(result, (uint256));
+        uint256 balanceBefore = Token(tokenOut).balanceOf(address(this));
+        uni.swap(tokenOut, address(this), amount); // FIX: hard-coded swap(); its output is paid to the pool
+        decodedOut = Token(tokenOut).balanceOf(address(this)) - balanceBefore; // FIX: count what arrived, not a decoded return word
+        require(decodedOut > 0, "no output"); // FIX: a swap that returns nothing reverts
         tokenIn;
     }
```

The patched copy also replaces the file's header line about the preserved `@> VULN` line with a
note that the changed lines are marked `FIX`. The `Exploit` contract is unchanged.

**Why it stops the exploit.** The theft has two steps: `reBalance` sends the pool's WETH to the
integration and runs a call that swaps nothing back, then the attacker calls the integration's
`swap()` to pay that WETH to themselves. Both steps are closed. The caller can no longer pick the
call: the PoC's `quoteExactInput` calldata is not empty, so `reBalance` reverts with
`swap data not accepted` before any WETH moves and `run()` reverts with it; the pool keeps its
5 WETH and the attacker gets nothing. With empty calldata the pool's own `swap()` call pays the
output to the pool. And the integration only pays out to the pool: a direct `swap()` from anyone
else reverts with `only pool`, and `setPool` cannot be called a second time (`pool set`). That
matters because the model's `swap()` takes no input. It just pays out a token the integration
holds, so after a `reBalance` into another token (an honest WETH-to-DAI rebalance, or an
attacker-chosen output token) the WETH input stays in the integration. The patch tests try exactly
that: an attacker mints 5 of a junk token to the integration, calls
`reBalance(weth, junk, …, 5 ether, false, "")` and then `swap(weth, attacker, 5 ether)`. The swap
reverts and the attacker holds 0 WETH. The pool receives the 5 junk tokens at the model's 1:1
rate. A worthless output token is something only a real market price plus a slippage floor can
catch, and who may rebalance whose funds is MixBytes' separate Critical 1 finding (Broken
authorization), not part of this patch.

**Provenance.** MixBytes recommended removing `_swapData`, hard-coding the call to `swap()`,
validating the swap result and adding a `minAmount` check
([report, Critical 4](https://github.com/mixbytes/audits_public/blob/master/Liquorice/README.md#4-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft)),
and marks the finding Fixed in Liquorice commit `6100e3f`. That repository is not public, but the
deployed contracts listed in the report are verified on Etherscan. In the deployed `LendingPool`
(embedded in [LendingPoolsFactory](https://etherscan.io/address/0xE95bd2A4a36F9f4ba0Ab0bE6b8487515aEEd3A75#code)),
`rebalance()` has no calldata parameter: it calls `ISwapConnector.trade(..., _minReceiveQuantity, ...)`
directly and uses the amount it returns. The deployed
[UniswapV3TradeIntegration](https://etherscan.io/address/0x9e5e47f16bb3403431fab8ac9067ff6e5087cc81#code)
pulls its input with `transferFrom` inside the same `trade` call and reverts when the receiver's
balance grew by less than `_minReceiveQuantity`. The patch follows that shape with one deviation:
it keeps `reBalance`'s signature and rejects a non-empty `_swapData` instead of deleting the
parameter, so the entry point stays callable and the check runs inside it. With the signature
kept there is no parameter for a `minAmountOut`, so the result check is the balance delta plus a
non-zero requirement; the model's `swap()` pays out 1:1, so a floor would catch nothing more here.
The model's `swap()` also has no input leg, so "the trade uses up its own input" cannot be
reproduced; the `only pool` guard is our adaptation that gives the same guarantee here: whatever
the pool sends to the integration can only be paid out to the pool. The `FIX:` comment in the
original PoC file (re-encode a `swap` call and keep `abi.decode`) was not used: `swap()` returns
no data, so that `abi.decode` would revert on every honest call.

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
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `swap data not accepted`; pool keeps its 5 WETH, attacker and integration at 0 |
| `test_patched_attackerChosenTokenOutCannotSweepIntegration` | PASS: empty calldata with a junk output token; the follow-up `swap(weth, attacker, 5 ether)` reverts with `only pool`, re-binding reverts with `pool set`; attacker 0 WETH, the 5 WETH input stays in the integration, the pool holds the 5 junk tokens |
| `test_patched_rebalanceLeavesNothingToSweep` | PASS: empty calldata with WETH as output; the 5 WETH comes back to the pool, `decodedOut` 5e18, the integration holds 0 and a direct `swap()` reverts with `only pool` |
| `test_patched_rebalanceSwapsAndRejectsCalldata` | PASS: 5 WETH in, 5 DAI back to the pool; a well-formed `swap()` call passed as `_swapData` reverts with `swap data not accepted`, a zero-amount rebalance reverts with `no output`; a third party's `swap()` of the 5 WETH the integration received reverts with `only pool` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed pool. "Go to the fix" stops on the new check at the top of
`LendingPool.reBalance`, which rejects the attacker's calldata before any WETH leaves the pool.

## How to reproduce

```bash
cd 49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft_exp
forge test -vv
```

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/49434-arbitrary-call-in-lendingpoolrebalance-leads-to-asset-theft.md
- MixBytes Liquorice report: https://github.com/mixbytes/audits_public/blob/master/Liquorice/README.md
- Audited `LendingPool.reBalance`: https://github.com/Liquorice-HQ/contracts/blob/a5b4c6a56df589b8ea4f6c7b8cb028b1723ad479/src/contracts/LendingPool.sol#L229

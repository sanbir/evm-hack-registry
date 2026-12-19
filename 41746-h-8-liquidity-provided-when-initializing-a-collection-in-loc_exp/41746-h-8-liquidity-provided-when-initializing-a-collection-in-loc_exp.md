# Flayer: collection initializer liquidity is owned by the implementation and cannot be removed

> **Vulnerability classes:** vuln/dos/frozen-funds · vuln/logic/missing-check

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/41746-h-8-liquidity-provided-when-initializing-a-collection-in-loc.md -->
<!-- date: 2024-08 -->

## Key info

| Field | Value |
|---|---|
| **Loss** | 10 WETH and 10 collection tokens left in the pool. The depositor's balances are 0 |
| **Vulnerable contract** | `UniswapImplementation.initializeCollection` |
| **Attacker EOA** | `0x1111111111111111111111111111111111111111` |
| **Attack contract** | `Exploit` |
| **Attack tx** | `Exploit.run()` |
| **Chain / block / date** | Ethereum model · block 0 · 2024-08 |
| **Compiler** | solc 0.8.27, cancun, via IR |
| **Bug class** | The only `PoolManager.unlock` adds liquidity credited to the implementation |

## TL;DR

Initializing a collection is the only call to `PoolManager.unlock`. The callback adds liquidity, and the pool records `msg.sender` as the owner. That sender is the implementation, not the user who paid. A different peripheral cannot remove the position. 10 WETH and 10 collection tokens stay in the pool. An implementation that removes liquidity itself, because it is the recorded owner, returns both sides to the user.

## Background

Sherlock's August 2024 Flayer contest, issue 248 (H-8), reported by Feder and several duplicates. Uniswap v4 credits a liquidity position to the contract that calls `modifyLiquidity`. The implementation never calls `unlock` again, and the callback casts the delta so it can only be positive.

## The vulnerable code

```solidity
function initializeCollection(uint256 _amount0, uint256 _amount1) external {
    if (msg.sender != locker) revert CallerIsNotLocker();
    weth.approve(address(pool), _amount0);
    col.approve(address(pool), _amount1);
    // @> VULN: the only PoolManager.unlock. Liquidity is credited to this contract and never removed
    pool.unlock(abi.encode(_amount0, _amount1));
}
```

Inside the callback the delta is `int256(uint256(amount0))`, the same positive-only cast the report shows at `liquidityDelta: int(uint(params.liquidityDelta))`.

## Root cause

The position owner is the peripheral that calls `modifyLiquidity`. The user has no function that makes the implementation unlock the pool with a negative delta. Another contract's `modifyLiquidity` looks up a different owner and reverts.

## Preconditions

- The user holds 10 WETH and 10 collection tokens and approves the locker.
- `initializeCollection` is the only unlock path.
- The pool records `liquidityOf[msg.sender]`.

## Attack walkthrough

1. The user calls `Locker.initializeCollection(10 ether, 10 ether)`.
2. The locker forwards both tokens to the implementation and the implementation calls `unlock`.
3. The callback adds liquidity. `liquidityOf[implementation]` becomes 10 ether.
4. A second peripheral calls `modifyLiquidity` with a negative delta and reverts `not owner`.
5. The pool still holds 10 WETH and 10 collection tokens. The user's balances are 0.
6. The control implementation calls `modifyLiquidity` itself and forwards both sides back. The pool ends empty.

## Diagrams

```mermaid
flowchart TD
    A["User pays 10 WETH and 10 collection tokens through the locker"] --> B["Implementation is the only caller of unlock"]
    B --> C["VULN callback adds liquidity and the pool owner is the implementation"]
    C --> D["A different peripheral reverts not owner"]
    D --> E["10 WETH stays in the pool and the user balance is 0"]
    B --> F["Control implementation removes its own position"]
    F --> G["Control user receives both sides back"]
```

## Impact

The initializer loses the entire deposit: 10 WETH plus the collection side. There is no later function on the implementation that can unlock the pool for a withdrawal. The control returns both balances in full.

## Remediation

Remember the initializer, allow a negative `liquidityDelta`, and add a remove function that `unlock`s and forwards the tokens to that user. That is the mitigation in issue 248.

## Fix

**Let the initializer remove the opening position.** `initializeCollection` stores the user who called the locker and the WETH amount. `unlockCallback` applies the signed delta it is given, instead of casting that amount to `uint`. `removeLiquidity` lets that user unlock a negative delta and forwards both token balances. The storage added is two variables at the end of `UniswapImplementation`. `Locker.initializeCollection` keeps the same signature and passes `msg.sender`. `ImplementationFixed` is unchanged.

```diff
     Erc20 public col;
+    address public initializer;
+    uint256 public deposited0;
     error CallerIsNotLocker();

-    function initializeCollection(uint256 _amount0, uint256 _amount1) external {
+    function initializeCollection(address user, uint256 _amount0, uint256 _amount1) external {
         if (msg.sender != locker) revert CallerIsNotLocker();
+        initializer = user;
+        deposited0 = _amount0;
         weth.approve(address(pool), _amount0);
         col.approve(address(pool), _amount1);
-        pool.unlock(abi.encode(_amount0, _amount1));
+        pool.unlock(abi.encode(int256(_amount0), _amount0, _amount1));
     }

+    function removeLiquidity() external {
+        require(msg.sender == initializer, "initializer");
+        pool.unlock(abi.encode(-int256(deposited0), uint256(0), uint256(0)));
+        weth.transfer(initializer, weth.balanceOf(address(this)));
+        col.transfer(initializer, col.balanceOf(address(this)));
+    }

     function unlockCallback(bytes calldata data) external returns (bytes memory) {
         require(msg.sender == address(pool), "lock");
-        (uint256 amount0, uint256 amount1) = abi.decode(data, (uint256, uint256));
-        int256 liquidityDelta = int256(uint256(amount0));
+        (int256 liquidityDelta, uint256 amount0, uint256 amount1) = abi.decode(data, (int256, uint256, uint256));
         pool.modifyLiquidity(liquidityDelta, amount0, amount1);
         return "";
     }

-        impl.initializeCollection(amount0, amount1);
+        impl.initializeCollection(msg.sender, amount0, amount1);
```

**Why it stops the exploit.** `Exploit.run()` still deposits 10 WETH and 10 collection tokens, the implementation still owns that position, and the other peripheral still reverts `not owner`. The deposit is no longer stuck: `removeLiquidity` from that user unlocks with `-10 ether`, the pool pays both balances back, and the user holds 10 WETH and 10 collection tokens again. The pool holds 0 of each. A call from `0xBEEF` reverts `initializer` and leaves the 10 WETH in the pool.

**Provenance.** This is the mitigation in [Sherlock issue 248](https://github.com/sherlock-audit/2024-08-flayer-judging/issues/248): store the initializer, allow a negative delta, and add a remove function that only that user can call. The issue is labeled Sponsor Confirmed and Will Fix. The contest `UniswapImplementation` still has one positive `unlock`, and no later fix commit for that function was found. This model has one collection, so the recommended mapping is a single address. The locker is the only caller the implementation accepts, so the locker passes `msg.sender`. Recording `msg.sender` inside the implementation would store the locker, and the user could not remove. `Exploit.run()` never calls a withdraw, so the patched Playground runs that same `run()` and then `removeLiquidity` from the exploit. The pool's WETH balance is the page's profit measure, and without the second call it would still show the 10 WETH deposit.

**Verified with Foundry.** The patched copy is [patch/src/test/41746-h-8-liquidity-provided-when-initializing-a-collection-in-loc.sol](patch/src/test/41746-h-8-liquidity-provided-when-initializing-a-collection-in-loc.sol). [test/41746-h-8-liquidity-provided-when-initializing-a-collection-in-loc_patch.sol](test/41746-h-8-liquidity-provided-when-initializing-a-collection-in-loc_patch.sol) runs the same `Exploit` against it.

```bash
cd 41746-h-8-liquidity-provided-when-initializing-a-collection-in-loc_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_initializer_liquidity_stays_in_the_pool` (control, original code) | PASS: pool holds 10 WETH and 10 collection tokens, `liquidityOf(impl)` is 10 ether, user balances are 0 |
| `test_control_same_caller_can_remove_the_liquidity` (control, `ImplementationFixed`) | PASS: `removeLiquidity` returns 10 WETH and 10 collection tokens, pool ends at 0 |
| `test_patched_exploitBlocked` (same `run()`, patched code) | PASS: after `run()` the pool holds 10 and 10 and `0xBEEF` reverts `initializer`; after the user's `removeLiquidity` the pool holds 0, liquidity is 0, and the user holds 10 WETH and 10 collection tokens |
| `test_patched_initializerCanWithdraw` (functionality) | PASS: initialize still fills the pool with 10 and 10, `peripheral.pull` reverts `not owner`, a stranger reverts `initializer`, and the initializer receives 10 WETH and 10 collection tokens |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched**. The patched run is the same `run()`, then `removeLiquidity` from the initializer. "Go to the fix" stops on the negative `unlock` inside `removeLiquidity`. The pool ends with 0 WETH.

## How to reproduce

```bash
cd 41746-h-8-liquidity-provided-when-initializing-a-collection-in-loc_exp
forge test -vv
```

`test_exploit_initializer_liquidity_stays_in_the_pool` asserts 10 WETH and 10 collection tokens in the pool and zero on the user. `test_control_same_caller_can_remove_the_liquidity` asserts both balances return. Captured output is `output.txt`.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/41746-h-8-liquidity-provided-when-initializing-a-collection-in-loc.md
- Sherlock issue 248: https://github.com/sherlock-audit/2024-08-flayer-judging/issues/248

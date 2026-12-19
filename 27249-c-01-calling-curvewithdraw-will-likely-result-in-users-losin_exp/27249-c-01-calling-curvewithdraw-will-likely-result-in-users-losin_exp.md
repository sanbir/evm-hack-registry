<!-- source-auditvault: 27249-c-01-calling-curvewithdraw-will-likely-result-in-users-losin -->
# Pino C-01 — `Curve::withdraw` strands users' native ETH

Calling the Pino router's `Curve.withdraw` to remove liquidity from a Curve pool that pays out **native ETH** leaves that ETH permanently stuck in the router. The withdrawn ETH becomes recoverable only by the contract `owner`, so the withdrawing user loses the ETH value of their position.

## Real source

- Repo: [`nitolabs/pino-contract`](https://github.com/nitolabs/pino-contract) (private today; the audited tree survives in [`matinkaboli/pino-contract-v1`](https://github.com/matinkaboli/pino-contract-v1) and as Etherscan-verified deployments).
- Audited commit: `e11214c8eb52fd967d496888999b0327a8f28a93` (Pashov review commit).
- Vulnerable file: `contracts/protocols/v2/Curve.sol` — `Curve.withdraw(uint256,uint256[2],ICurvePool)`.
- Report: [Pashov 2023-09-01 Pino](https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-09-01-Pino.md), [AuditVault #27249](https://github.com/Auditware/AuditVault/blob/main/findings/27249-c-01-calling-curvewithdraw-will-likely-result-in-users-losin.md).

The real `Curve.sol`, `BaseProtocolProxy.sol`, `Multicall.sol`, `Permit.sol`, and the `ICurve`/`ICurvePool`/`IWETH9`/`IPermit2` interfaces are vendored unmodified under `src/pino/` and deployed in the PoC. The only mock is `src/mocks/MockVenue.sol` — a minimal Curve-style ETH pool (the opaque external venue) plus a minimal WETH9 and a stETH-like ERC20.

## Root cause

`Curve.withdraw` simply forwards to `remove_liquidity`:

```solidity
function withdraw(uint256 _amount, uint256[2] calldata _minAmounts, ICurvePool _pool) external payable {
    _pool.remove_liquidity(_amount, _minAmounts);   // returns NATIVE ETH to this router for ETH pools
    emit Withdraw(msg.sender, address(_pool));       // ... but the ETH is never wrapped or forwarded
}
```

For a Curve pool that holds ETH (e.g. the stETH pool), `remove_liquidity` sends **native ETH** to the caller — the Pino router. `withdraw` never wraps it to WETH and never forwards it to the user. The router's only user-facing exits are:

- `sweepToken(IERC20,address)` — moves an **ERC20** balance, not native ETH;
- `unwrapWETH9(address)` — unwraps the router's **WETH** balance, which is `0` here.

There is no `sweepETH`. So the ETH sits as the router's raw balance, retrievable only by the owner via `withdrawAdmin(address)`. The sibling functions `withdrawOneCoinI/U` handle this correctly — they wrap the received ETH (`weth.deposit{value: balanceAfter - balanceBefore}()`), which is exactly the fix the report recommends for `withdraw`.

## Exploit walkthrough (concrete numbers)

1. A user supplies `1 ETH` of liquidity through the real router (`deposit` -> `pool.add_liquidity{value: 1 ETH}`); the pool mints LP to the router — the withdrawal precondition.
2. The user calls `withdraw(1e18, [0,0], pool)`. `remove_liquidity` returns `1 ETH` **natively** to the router. `withdraw` does not wrap it -> the router's ETH balance is `1 ETH`, its WETH balance is `0`.
3. The user calls `unwrapWETH9(user)` — the router holds `0` WETH, so nothing is sent. The user has no other ETH exit.
4. The `owner` calls `withdrawAdmin(attacker)` and pockets the stranded `1 ETH`.

Net settlement: the user deposited `1 ETH`, recovered `0`, and the owner/attacker captured `1 ETH`. The contrast test proves the same pool ETH is fully recoverable through `withdrawOneCoinU` (it wraps to WETH, then `unwrapWETH9` returns the full `1 ETH`).

```mermaid
sequenceDiagram
    actor User
    participant Router as Pino Curve router
    participant Pool as Curve ETH pool
    actor Owner
    User->>Router: deposit{value: 1 ETH}([1e18,0], pool)
    Router->>Pool: add_liquidity{value: 1 ETH}
    Pool-->>Router: mint LP (1e18)
    User->>Router: withdraw(1e18, [0,0], pool)
    Router->>Pool: remove_liquidity(1e18, [0,0])
    Pool-->>Router: send 1 ETH (NATIVE)
    Note over Router: withdraw never wraps ETH -> 1 ETH stranded
    User->>Router: unwrapWETH9(user)
    Note over Router: WETH balance = 0 -> user recovers nothing
    Owner->>Router: withdrawAdmin(attacker)
    Router-->>Owner: 1 ETH (user's loss = owner's gain)
```

## Reproduce

```
_shared/run-poc/run_poc.sh 27249-c-01-calling-curvewithdraw-will-likely-result-in-users-losin_exp -vvvvv
```

Both tests pass: `test_27249_withdraw_strands_user_eth` (the loss) and `test_27249_withdrawOneCoin_wraps_and_is_recoverable` (the contrast).

## Fix

**Wrap the ETH that Curve.withdraw receives from remove_liquidity.** `withdraw` now records the router's ETH balance around `remove_liquidity` and deposits any increase into WETH, the same lines `withdrawOneCoinI` and `withdrawOneCoinU` already use. Storage layout and the external interface stay as they are. This is the fix Pino shipped ([commit 976b1df4](https://github.com/matinkaboli/pino-contract-v1/commit/976b1df4c76b9951d67215159cec1289e2188921)).

```diff
     function withdraw(uint256 _amount, uint256[2] calldata _minAmounts, ICurvePool _pool) external payable {
+        uint256 balanceBefore = address(this).balance;
+
         _pool.remove_liquidity(_amount, _minAmounts);
 
+        uint256 balanceAfter = address(this).balance;
+
+        if (balanceAfter > balanceBefore) {
+            // Calculate the ETH received and wrap it to WETH
+            weth.deposit{value: balanceAfter - balanceBefore}();
+        }
+
         emit Withdraw(msg.sender, address(_pool));
     }
```

**Why it stops the exploit.** The victim withdraws 1 LP. `remove_liquidity` sends 1 ETH to the router, and `withdraw` wraps that 1 ETH, so the router holds 1 WETH and 0 native ETH. `unwrapWETH9` pays the victim 1 ETH. `run()` then requires the victim's balance to be 0 and reverts with `victim unexpectedly recovered ETH`. `withdrawAdmin` never runs. The patched Playground records profit 0; the revert undoes the deposit, so the victim still holds the pre-funded 1 ETH.

**Provenance.** Pashov C-01 recommended wrapping the ETH in `withdraw` the same way as `withdrawOneCoinI` and `withdrawOneCoinU` ([Pashov 2023-09-01 Pino](https://github.com/solodit/solodit_content/blob/main/reports/Pashov/2023-09-01-Pino.md)). Pino shipped that function body in [commit 976b1df4](https://github.com/matinkaboli/pino-contract-v1/commit/976b1df4c76b9951d67215159cec1289e2188921) (`fix: c 01 calling curve withdraw can result in users losing ETH`). The patch copies those lines verbatim. `nitolabs/pino-contract` is private; the commit is on `matinkaboli/pino-contract-v1`, the surviving tree named above.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/27249-c-01-calling-curvewithdraw-will-likely-result-in-users-losin.sol](patch/src/test/27249-c-01-calling-curvewithdraw-will-likely-result-in-users-losin.sol);
[test/27249-c-01-calling-curvewithdraw-will-likely-result-in-users-losin_patch.sol](test/27249-c-01-calling-curvewithdraw-will-likely-result-in-users-losin_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_27249_withdraw_strands_user_eth` (control, original code) | PASS: user recovers 0 ETH, the router holds 1 ETH unwrapped, the owner takes that 1 ETH |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `victim unexpectedly recovered ETH`; victim still holds 1 ETH; owner balance 0; router holds no ETH, no WETH, and no LP |
| `test_patched_withdrawWrapsEthAndUserRecovers` (honest withdraw) | PASS: `withdraw` wraps the 1 ETH, the user unwraps the full 1 ETH, and 0.5 ETH of pre-existing fee stays native for the owner |
| `test_patched_erc20WithdrawRemainsSweepable` (token-only withdraw) | PASS: a 1 stETH withdraw wraps nothing, and `sweepToken` returns the full 1 stETH |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed router. "Go to the fix" stops on the `weth.deposit` that wraps the 1 ETH `remove_liquidity` just returned.

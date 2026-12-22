# Notional Exponent H-9: hardcoded `use_eth = true` on Curve V2 exit locks WETH-vault funds

> **Vulnerability classes:** curve-integration · enter/exit-asymmetry · native-eth-vs-weth · locked-funds
>
> **Reproduction:** a faithful minimal reproduction of `CurveConvex2Token._enterPool` /
> `_exitPool` (Sherlock `2025-06-notional-exponent`, `CurveConvex2Token.sol` @ main).
> The vulnerable enter/exit pair is reproduced **verbatim** (marked `@>`); the Curve V2
> pool, WETH, and the STUCK-WETH harm probe are faithful minimal doubles. Local deploy,
> no fork.

<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/62490-h-9-hardcoded-useeth-true-in-remove-liquidity-one-coin-or-re.md -->
<!-- date: 2025-06 -->

## Root cause

Notional's Curve V2 single-sided LP vault computes the `use_eth` flag **dynamically on
entry** but **hardcodes it to `true` on exit**.

Entry (`_enterPool`) — correct:

```solidity
return ICurve2TokenPoolV2(CURVE_POOL).add_liquidity{value: msgValue}(
    amounts, minPoolClaim, 0 < msgValue // use_eth = true if msgValue > 0
);
```

A vault whose primary token is **WETH** (not native ETH) enters with `msgValue == 0`,
so `use_eth == false` and the pool pulls WETH. Correct.

Exit (`_exitPool`) — the bug:

```solidity
exitBalance = ICurve2TokenPoolV2(CURVE_POOL).remove_liquidity_one_coin(
    poolClaim, _PRIMARY_INDEX, _minAmounts[_PRIMARY_INDEX], true, address(this) // @> use_eth hardcoded true
);
```

When the pool's primary coin is WETH (so `ETH_INDEX == _PRIMARY_INDEX`), `use_eth == true`
makes the Curve pool **unwrap WETH to native ETH and send ETH** to the vault. But the
vault entered with WETH and has **no way to receive native ETH** (no `receive()`), so the
transfer reverts. Every `remove_liquidity_one_coin` / `remove_liquidity` call from the
vault reverts → the position can never be exited → the deposited WETH is **permanently
stuck**.

## Impact

- **Permanent loss of access to funds.** Any WETH-primary Curve V2 vault position can be
  entered but never withdrawn — the exit reverts on the native-ETH send. In the PoC, a
  10 WETH deposit is locked forever.
- Triggers on normal use, no attacker required; it's a self-inflicted freeze on the whole
  vault's WETH inventory for the affected pools (e.g. t/ETH, cvxETH — WETH is coin0).

## Attack walkthrough

```mermaid
flowchart TD
  A["WETH vault deposits 10 WETH"] --> B["_enterPool: use_eth = (0 < msgValue) = false"]
  B --> C["pool pulls WETH, mints LP (correct)"]
  C --> D["_exitPool: remove_liquidity_one_coin(..., use_eth = TRUE)"]
  D --> E["pool unwraps WETH → native ETH, sends ETH to the vault"]
  E --> F{"vault has receive()?"}
  F -->|"no"| G["ETH send reverts → withdrawal reverts → 10 WETH stuck forever"]
```

## PoC

Registry (Foundry, local deploy — exploit path + a fixed-symmetry control):

```bash
cd 62490-h-9-hardcoded-useeth-true-in-remove-liquidity-one-coin-or-_exp
forge test -vv
```

Expected: `test_withdrawReverts_fundsStuck` PASS (withdrawal reverts with
`"eth transfer failed"`; 10 WETH locked; depositor recovers 0) and
`test_control_useEthFalse_withdrawSucceeds` PASS (exit with `use_eth = false` returns the
full 10 WETH). The browser EVM Playground is served at
`/hacks/62490-h-9-hardcoded-useeth-true-in-remove-liquidity-one-coin-or-/`.

## Remediation

Compute `use_eth` symmetrically with entry (i.e. `false` for a WETH vault), or unwrap on
entry / re-wrap on exit consistently. Never hardcode `use_eth = true` when the vault's
primary token is WETH rather than native ETH:

```diff
-    poolClaim, _PRIMARY_INDEX, _minAmounts[_PRIMARY_INDEX], true, address(this)
+    poolClaim, _PRIMARY_INDEX, _minAmounts[_PRIMARY_INDEX], TOKEN_1 == ETH, address(this)
```

## Fix

**Exit the Curve V2 pool with `use_eth` only when the vault's token is native ETH.**
`_exitPool` no longer hardcodes `use_eth = true`; it passes `address(TOKEN_1) == address(0)`
(Notional's `ETH_ADDRESS`), which is `false` for a WETH vault, the same value `_enterPool`
uses. Nothing else changes: no new state, same functions and interface. This is the fix
Notional shipped ([commit 892c387](https://github.com/notional-finance/notional-exponent/commit/892c387086245c97fc9a95272e35b6ab8d2933d6)).

```diff
     function _exitPool(uint256 poolClaim, uint256[] memory _minAmounts) internal returns (uint256 exitBalance) {
-        // @> BUG: use_eth is HARDCODED to true, even though the vault entered with WETH.
-        // @> The pool unwraps WETH and sends NATIVE ETH here, which this WETH vault
-        // @> cannot receive → the exit reverts → funds are stuck.
+        // FIX: ask for native ETH only when the vault's token really is native ETH
+        // (Notional's ETH_ADDRESS = address(0)). A WETH vault now exits with
+        // use_eth = false, symmetric with its entry, and the pool returns WETH.
         exitBalance = ICurve2TokenPoolV2(CURVE_POOL).remove_liquidity_one_coin(
-            poolClaim, _PRIMARY_INDEX, _minAmounts[_PRIMARY_INDEX], true, address(this)
+            poolClaim, _PRIMARY_INDEX, _minAmounts[_PRIMARY_INDEX], address(TOKEN_1) == address(0), address(this)
         );
     }
```

**Why it stops the exploit.** The position got stuck because the exit asked the pool to unwrap
WETH and push native ETH at a vault that holds WETH and has no `receive()`. With the fix the
flag is `false`, the pool takes the `weth.transfer` branch and returns the coin as WETH, so
`withdraw(10 WETH)` succeeds: the vault gets its 10 WETH back, its LP balance in the pool is 0,
and the stuck-funds probe records 0 STUCK-WETH instead of 10.

**Provenance.** Notional first answered the finding with
[PR #26](https://github.com/notional-finance/notional-exponent/pull/26), which re-wraps ETH
received on exit but still passed `use_eth = true`; it then replaced the hardcoded flag with
`TOKEN_1 == ETH_ADDRESS` (commit 961d50b) and `TOKEN_1 == ETH_ADDRESS || TOKEN_2 == ETH_ADDRESS`
(commit 892c387), which is the finding's recommended mitigation. This PoC's vault has only a
primary `TOKEN_1` (no `TOKEN_2`), so the shipped expression reduces to
`address(TOKEN_1) == address(0)`. In Notional's code the vault (a proxy with a `receive()`)
accepts the native ETH and, as the finding shows, never re-wraps it, so the user is paid
nothing; the PoC models the same loss as a vault that
rejects the ETH, and the fix removes both because no native ETH is sent at all.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/62490-h-9-hardcoded-useeth-true-in-remove-liquidity-one-coin-or-.sol](patch/src/test/62490-h-9-hardcoded-useeth-true-in-remove-liquidity-one-coin-or-.sol);
[test/62490-h-9-hardcoded-useeth-true-in-remove-liquidity-one-coin-or-_patch.sol](test/62490-h-9-hardcoded-useeth-true-in-remove-liquidity-one-coin-or-_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_withdrawReverts_fundsStuck` (control, original code) | PASS: withdrawal reverts with `eth transfer failed`; 10 WETH locked, depositor recovers 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: withdrawal succeeds; 0 STUCK-WETH, 10 WETH back in the vault, 0 LP left in the pool |
| `test_patched_depositAndWithdrawReturnWeth` (functionality) | PASS: deposit 10 WETH, exit 4 + 6 WETH; both exits return WETH 1:1 |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed vault. "Go to the fix" stops on the `remove_liquidity_one_coin`
call that now passes `use_eth = false`.

## References

- Sherlock 2025-06-notional-exponent, issue #691: https://github.com/sherlock-audit/2025-06-notional-exponent-judging/issues/691
- Vulnerable code: https://github.com/sherlock-audit/2025-06-notional-exponent/blob/main/notional-v4/src/single-sided-lp/CurveConvex2Token.sol#L244

# Surge — public collectFees with amountOutMin 0 lets the caller take 4 fee tokens

> **Vulnerability classes:** vuln/defi/slippage · vuln/access-control/missing-auth · vuln/defi/sandwich-attack

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers.md -->
<!-- date: 2024-12 -->

## Key info

| | |
|---|---|
| **Protocol** | Surge PositionManager |
| **Finding** | Shieldify H-01, AuditVault 55140 |
| **Vulnerable code** | `collectFees` calls `_swapToVolt`, which sets `amountOutMin = 0` |
| **Harm** | 4 accrued fee tokens are sent to the caller. The manager receives 1 wei of VOLT. |
| **Chain** | local synthetic |

## TL;DR

`collectFees` has no access check. `_swapToVolt` hardcodes `amountOutMin` to 0 and swaps the manager's whole fee balance. A router that honors that minimum sends the 4 fee tokens to the caller and returns 1 wei of VOLT. Setting the minimum to the input amount makes the same router revert, and the 4 stay in the manager.

## The vulnerable code

```solidity
function collectFees() external {
    uint256 amount = fee.balanceOf(address(this));
    _swapToVolt(address(fee), amount);
}

// There is no slippage control
// @> VULN: amountOutMin is hardcoded to 0, and collectFees is callable by anyone.
uint256 amountOutMin = 0;
```

## Root cause

The swap's floor is a constant 0, and the function that triggers the swap is permissionless. The caller chooses the moment and the router fills at the worst price the constant allows, which is any output at all.

## Preconditions

The manager holds 4 fee tokens. The router will fill a swap whose minimum is 0 and will reject a minimum equal to the input. Anyone can call `collectFees`.

## Attack walkthrough

1. 4 fee tokens are minted to the manager.
2. The caller calls `collectFees`. There is no admin check.
3. `amountOutMin` is set to 0. The router accepts it, pulls the 4 from the manager, and sends them to the caller. The manager is minted 1 wei of VOLT.
4. The caller holds 4. The manager holds 0 of the fee token.

The control calls the swap with `minOut` equal to 4. The router reverts and the manager still holds 4.

## Diagrams

```mermaid
flowchart TD
    A["Manager holds 4 fee tokens"] --> B["Anyone calls collectFees"]
    B --> C["VULN: amountOutMin is 0"]
    C --> D["Router sends the 4 to the caller"]
    D --> E["minOut of 4 reverts and the 4 stay"]
```

## Impact

The caller extracts 4 fee tokens that were accrued to the manager. The manager is left with 1 wei of VOLT.

## Remediation

Restrict `collectFees` to an admin, or pass a caller-supplied `amountOutMin` into `_swapToVolt` and revert when the router returns less.

## Fix

**Set the VOLT swap floor to the fee tokens put in.** `_swapToVolt` sets `amountOutMin` to `amountIn` instead of 0. That is the only change: the storage layout and the `collectFees()` signature stay as they are.

```diff
     function _swapToVolt(address tokenIn, uint256 amountIn) internal {
         if (amountIn == 0) return;
         require(tokenIn != address(0), "Invalid token");
         require(tokenIn != address(volt), "Invalid token");
-        // There is no slippage control
-        // @> VULN: amountOutMin is hardcoded to 0, and collectFees is callable by anyone.
-        uint256 amountOutMin = 0;
+        // The floor is the fee-token amount put in.
+        // FIX: amountOutMin equals amountIn, so a 1-wei fill is rejected.
+        uint256 amountOutMin = amountIn;
         fee.approve(address(router), amountIn);
         router.swap(tokenIn, amountIn, amountOutMin, msg.sender, volt);
     }
```

**Why it stops the exploit.** `run()` still mints 4 ether of the fee token and calls `collectFees()`. The swap is sent with `amountOutMin` of 4 ether. This router fills only when `amountOutMin` is 1 wei or less, so `require(amountOutMin <= 1, "min")` reverts and the transfer does not run. Profit is 0. With the 4 ether already in the manager, `collectFees` reverts and the manager still holds 4 ether, the caller holds 0, and the manager's VOLT balance stays 0.

**Provenance.** Shieldify H-01 ([Surge security review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Surge-Security-Review.md)) recommends access control on `collectFees`, or a caller-supplied minimum in `_swapToVolt`. The report marks the finding Fixed. The repository link and the fixes-review commit are both N/A, and no patched `PositionManager` was found. The slippage branch is the one that holds in this model: the caller deploys the manager, so an owner set in the constructor would be that caller. The floor is `amountIn`, the same minimum the control passes to `collectFixed(4 ether)`.

**Verified with Foundry.** The patched copy is
[patch/src/test/55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers.sol](patch/src/test/55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers.sol);
[test/55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers_patch.sol](test/55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers_patch.sol)
runs the same `Exploit` against it.

```bash
cd 55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers_exp
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_exploit_open_collect_with_zero_min_takes_4` (control, original code) | PASS: caller holds 4 ether, manager holds 0 |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `min`; with 4 ether already in the manager, `collectFees` reverts and the manager still holds 4 ether, the caller holds 0, VOLT stays 0 |
| `test_patched_floorMetSwapStillCollects` (functionality) | PASS: an empty `collectFees` is a no-op; 1 wei meets the router's fill (caller receives 1 wei, manager receives 1 wei of VOLT); 2 wei stay in the manager |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `router.swap` call that passes `amountOutMin` of 4 ether.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers.md
- Shieldify report (Surge, Buy and Burn, December 2024): https://github.com/shieldify-security/audits-portfolio-md/blob/main/Surge-Security-Review.md
- Blamed function: `PositionManager._swapToVolt`, `uint256 amountOutMin = 0`, reached from public `collectFees`.

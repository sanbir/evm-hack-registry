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

**Remove the public zero-minimum collectFees and require the owner and an explicit minimum.** The zero-argument public `collectFees()` is replaced by `collectFees(uint256 amountOutMin)`, which only the owner (the deployer) may call, and `_swapToVolt` passes that floor, in VOLT, to the router instead of a constant 0. `collectFixed` gets the same owner check. `owner` is appended after the last state variable; the line numbers of `collectFees`, the `router.swap` call and `run()` stay as they were.

```diff
     Router public router;
+    address public owner; // FIX: the deployer; the only account that may collect
 
     constructor(FeeToken _fee, Volt _volt, Router _router) {
         fee = _fee;
         volt = _volt;
         router = _router;
+        owner = msg.sender;
     }
 
-    function collectFees() external {
+    function collectFees(uint256 amountOutMin) external {
+        require(msg.sender == owner, "owner"); // FIX: no permissionless trigger
         uint256 amount = fee.balanceOf(address(this));
-        _swapToVolt(address(fee), amount);
+        _swapToVolt(address(fee), amount, amountOutMin);
     }
 
     function collectFixed(uint256 minOut) external {
+        require(msg.sender == owner, "owner"); // FIX: same gate
         uint256 amount = fee.balanceOf(address(this));
         fee.approve(address(router), amount);
         router.swap(address(fee), amount, minOut, msg.sender, volt);
     }
 
-    function _swapToVolt(address tokenIn, uint256 amountIn) internal {
+    function _swapToVolt(address tokenIn, uint256 amountIn, uint256 amountOutMin) internal {
         if (amountIn == 0) return;
         require(tokenIn != address(0), "Invalid token");
         require(tokenIn != address(volt), "Invalid token");
-        // There is no slippage control
-        // @> VULN: amountOutMin is hardcoded to 0, and collectFees is callable by anyone.
-        uint256 amountOutMin = 0;
+        // FIX: the floor is the caller's amountOutMin in VOLT, not a constant 0.
         fee.approve(address(router), amountIn);
         router.swap(tokenIn, amountIn, amountOutMin, msg.sender, volt);
     }
```

The patched copy of the Exploit changes only its call: `ICollectFees(address(manager)).collectFees()`, through a one-function interface at the end of the file, so it sends the same selector with no arguments.

**Why it stops the exploit.** `run()` still mints 4 ether of the fee token to the manager and sends `collectFees()`. The patched manager has no function for that selector and no fallback, so the call reverts with empty data before any swap, and `run()` reverts with it. The mint rolls back: the manager and the caller both end at 0 fee tokens and the manager holds no VOLT. With 4 ether already in the manager, the old selector still reverts, and a non-owner calling `collectFees(0)` or `collectFixed(0)` is refused with `owner`; the 4 ether stay in the manager.

**Provenance.** Shieldify H-01 ([Surge security review](https://github.com/shieldify-security/audits-portfolio-md/blob/main/Surge-Security-Review.md)) recommends access control on `collectFees()`, or removing it and having `_swapToVolt()` enforce a caller-specified minimum amount out. The report marks the finding Fixed, but its repository link and fixes-review commit are N/A, and no patched `PositionManager` was found. The patch combines both branches: a caller-specified minimum alone would not help, because an untrusted caller would pass 0, and an owner check alone would keep the constant 0 floor for the owner's own swaps. The owner is `msg.sender` in the constructor, which is our choice. Limit of this model: the cheatcode-free PoC deploys the manager from the `Exploit`, so the `Exploit` is the owner here. The recorded run is stopped because the permissionless zero-argument entry point is gone; the owner check is what refuses any other caller, as the forge test shows. `collectFixed` is a PoC helper with the same open trigger, so it gets the same check.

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
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with empty data; manager 0, caller 0, VOLT 0. With 4 ether pre-funded, `collectFees()` reverts, a non-owner's `collectFees(0)` and `collectFixed(0)` revert with `owner`, and the manager still holds 4 ether |
| `test_patched_ownerCollectsWithMinOut` (functionality) | PASS: through a fairly priced router (1 fee token = 2.5 VOLT) the owner collects 4 ether with a floor of 9.9 VOLT; the manager receives 10 VOLT and the router holds the 4 fee tokens. A floor of 10.1 VOLT reverts with `min` and the 4 stay. Against the PoC's 1-wei router, the same floor reverts and the 4 stay |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the same attack against the fixed code. "Go to the fix" stops on the `collectFees()` call in `run()` that now reverts.

## Sources

- AuditVault finding: https://github.com/Auditware/AuditVault/blob/main/findings/55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers.md
- Shieldify report (Surge, Buy and Burn, December 2024): https://github.com/shieldify-security/audits-portfolio-md/blob/main/Surge-Security-Review.md
- Blamed function: `PositionManager._swapToVolt`, `uint256 amountOutMin = 0`, reached from public `collectFees`.

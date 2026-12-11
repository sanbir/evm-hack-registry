# Superfluid Locker — Pumponomics can be skipped via `provideLiquidity`

> **Vulnerability classes:** access-roles · fee-theft · single-tx · known-pattern

> **Reproduction:** self-contained Foundry PoC with only `forge-std` — no fork.
> [output.txt](output.txt) · [test/58282-…sol](test/58282-h-2-pumponomics-can-be-skipped-when-using-fluidlockerprovide.sol).

<!-- non-defihacklabs -->
<!-- source-auditvault: https://github.com/Auditware/AuditVault/blob/main/findings/58282-h-2-pumponomics-can-be-skipped-when-using-fluidlockerprovide.md -->
<!-- date: 2025-06 -->

**AuditVault taxonomy:** `lang/solidity` · `sector/dex` · `sector/streaming` · `platform/sherlock` · `severity/high` · genome: `access-roles` · `loss-of-funds/fee-theft` · `single-tx`

---

## Key info

| | |
|---|---|
| **Impact** | **HIGH** — structural buy-pressure (pumponomics) bypassed; protocol loses swap/LP fee intent |
| **Protocol** | Superfluid Locker System — `FluidLocker.provideLiquidity` / `_pump` |
| **Vulnerable code** | Pumps only `msg.value * 1%` but LPs `WETH.balanceOf(locker)` |
| **Bug class** | Mismatch between pump base and LP inventory |
| **Finding** | Sherlock 2025-06-superfluid-locker-system · H-2 · #58282 · newspacexyz et al. |
| **Report** | [judging issue #210](https://github.com/sherlock-audit/2025-06-superfluid-locker-system-judging/issues/210) |
| **Source** | [AuditVault](https://github.com/Auditware/AuditVault/blob/main/findings/58282-h-2-pumponomics-can-be-skipped-when-using-fluidlockerprovide.md) |
| **Fix** | [superfluid-finance/fluid#27](https://github.com/superfluid-finance/fluid/pull/27) |
| **Compiler** | `^0.8.24` (PoC) |
| **Repo** | `sherlock-audit/2025-06-superfluid-locker-system@d8beaeed` |

---

## TL;DR

1. Owner pre-sends WETH into the locker (not via `provideLiquidity`).
2. Calls `provideLiquidity{value: dust}(supAmount)`.
3. Only `dust * 1%` is pumped (buy SUP); the position uses **all** WETH.
4. Full-sized LP with negligible pumponomics.

## Vulnerable code

```solidity
_pump(weth, ethAmount * BP_PUMP_RATIO / BP_DENOMINATOR); // @> VULN: ethAmount = msg.value only
uint256 ethLPAmount = IERC20(weth).balanceOf(address(this)); // full inventory
_createPosition(ethLPAmount, supAmount);
```

## Root cause

Pump sizing keys off `msg.value`; LP sizing keys off balance. Pre-funded WETH is LPd without being pumped.

## Preconditions

- Locker owner can transfer WETH in and call `provideLiquidity`.
- Locker holds FLUID for the SUP side of the position.

## Attack walkthrough

1. Deposit 1 ETH as WETH into the locker.
2. `provideLiquidity{value: 100 wei}(100e18 SUP)`.
3. `ethPumped == 1` (1% of 100); position holds ~1 ETH of WETH.

## Diagrams

```mermaid
sequenceDiagram
  participant Owner
  participant Locker as FluidLocker
  participant Pump as SwapRouter
  participant NPM as PositionManager
  Owner->>Locker: transfer WETH 1 ether
  Owner->>Locker: provideLiquidity value 100 wei
  Locker->>Pump: pump 1 wei only
  Locker->>NPM: mint with ~1 ether WETH
  Note over Locker: full LP dust pump
```

## Impact

Weakens Superfluid's intended buy-pressure; large LP positions can be opened while protocol fee/swap flow from pumponomics is nearly zero.

## Fix

**Size the LP from the ETH sent in the call, not the locker's WETH balance.** `provideLiquidity`
computes the pump slice once (`ethPumpAmount`) and passes `ethAmount - ethPumpAmount` to the
position instead of `WETH.balanceOf(address(this))`. Nothing else changes: same storage layout,
same interface, same `_pump`. This is the fix Superfluid shipped
([superfluid-finance/fluid#27](https://github.com/superfluid-finance/fluid/pull/27)).

```diff
         // Wrap ETH into WETH
         MockWETH(payable(weth)).deposit{value: ethAmount}();
 
-        // Pumponomics (market buy SUP with 1% of the provided paired asset)
-        _pump(weth, ethAmount * BP_PUMP_RATIO / BP_DENOMINATOR); // @> VULN: only pumps msg.value*1%; position uses full WETH balance
-        // FIX: pump against the full inventory that will be LPd, or size the LP from
-        //      (msg.value - pump) only — never mix pre-funded WETH without pumping it.
+        uint256 ethPumpAmount = ethAmount * BP_PUMP_RATIO / BP_DENOMINATOR;
 
-        // Get the amount of paired asset tokens in the locker (ALL WETH, including pre-funded)
-        uint256 ethLPAmount = MockWETH(payable(weth)).balanceOf(address(this));
+        // Pumponomics (market buy SUP with 1% of the provided paired asset)
+        _pump(weth, ethPumpAmount);
 
-        // Approve + create position with ALL available WETH + supAmount FLUID
+        // FIX: LP only the ETH sent in this call minus the pumped slice, not WETH.balanceOf(this)
+        uint256 ethLPAmount = ethAmount - ethPumpAmount;
+
+        // Approve + create position with this call's unpumped WETH + supAmount FLUID
         MockWETH(payable(weth)).approve(address(NONFUNGIBLE_POSITION_MANAGER), ethLPAmount);
         FLUID.approve(address(NONFUNGIBLE_POSITION_MANAGER), supAmount);
```

**Why it stops the exploit.** The attack relies on the position picking up WETH that was
transferred to the locker outside `provideLiquidity`. With the fix the dust call
`provideLiquidity{value: 100 wei}(100e18)` still pumps 1 wei, but the position gets only the
call's other 99 wei; the 1 ETH of pre-funded WETH stays in the locker. Every wei that enters a
position has paid the 1% pump (99 wei LP for 1 wei pumped). The exploit's check that the full
preload went into the position (`require(wethInPosition > PRELOAD_ETH * 99 / 100)`) reverts with
`full weth in position`, and the run is rolled back.

**Provenance.** The Sherlock judging thread records the fix in superfluid-finance/fluid PR #27
(merge commit `358737f`), which makes exactly these three changes to `FluidLocker.provideLiquidity`.
The PR's other change (test assumptions in `EPProgramManager.t.sol`) does not concern this bug.
The finding itself proposed no mitigation. The patch applies the shipped change to the PoC's
reduced `FluidLocker`.

**Verified with Foundry.** The patched copy of the PoC's contracts is
[patch/src/test/58282-h-2-pumponomics-can-be-skipped-when-using-fluidlockerprovide.sol](patch/src/test/58282-h-2-pumponomics-can-be-skipped-when-using-fluidlockerprovide.sol);
[test/58282-h-2-pumponomics-can-be-skipped-when-using-fluidlockerprovide_patch.sol](test/58282-h-2-pumponomics-can-be-skipped-when-using-fluidlockerprovide_patch.sol)
runs the same `Exploit` against it.

```bash
forge test --offline -vv
```

| Test | Result |
|---|---|
| `test_skipPumponomics` (control, original code) | PASS: 1 wei pumped, more than 0.99 ETH of WETH in the position |
| `test_patched_exploitBlocked` (same attack, patched code) | PASS: `run()` reverts with `full weth in position`; replaying the same steps pumps 1 wei, puts 99 wei in the position and leaves the 1 ETH preload in the locker |
| `test_patched_provideLiquidityPumpsOnePercent` (functionality) | PASS: `provideLiquidity{value: 1 ether}` pumps 0.01 ETH and puts 0.99 ETH plus 100 SUP in the position; non-owners still revert with `NOT_OWNER` |

**Try it.** In the EVM Playground above, switch from **Vulnerable** to **Patched** to replay the
same attack against the fixed locker. "Go to the fix" stops on the line that now sizes the LP
from the call's own ETH.

## Sources

- [AuditVault #58282](https://github.com/Auditware/AuditVault/blob/main/findings/58282-h-2-pumponomics-can-be-skipped-when-using-fluidlockerprovide.md)
- [Sherlock judging #210](https://github.com/sherlock-audit/2025-06-superfluid-locker-system-judging/issues/210)
- [FluidLocker.sol@d8beaeed](https://github.com/sherlock-audit/2025-06-superfluid-locker-system/blob/d8beaeed47f766659a1600a87372a7905109aa3c/fluid/packages/contracts/src/FluidLocker.sol)

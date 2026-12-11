// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FluidLocker.provideLiquidity
// sizes the Uniswap position from the ETH sent in the call minus the pumped slice
// (`ethAmount - ethPumpAmount`) instead of `WETH.balanceOf(address(this))`, the fix
// Superfluid shipped in superfluid-finance/fluid PR #27. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58282-h-2-pumponomics-can-be-skipped-when-using-fluidlockerprovide.sol";

// Patch verification for finding 58282 (Superfluid Locker H-2, pumponomics skipped via
// pre-funded WETH). The control (the attack succeeds on the original code) is the PoC's
// own test, test/58282-h-2-pumponomics-can-be-skipped-when-using-fluidlockerprovide_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58282PatchTest is Test {
    /// Same attack, patched locker: the position gets only the dust call's unpumped ETH,
    /// so the exploit's check that the full 1 ETH preload went into the LP fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FluidLocker locker = e.locker();
        MockWETH weth = e.weth();
        MockNPM npm = e.npm();

        vm.expectRevert(bytes("full weth in position"));
        e.run{value: 2 ether}();

        // The run was rolled back: no position, nothing pumped.
        assertEq(locker.activePositionCount(), 0, "no position opened");
        assertEq(npm.lastWethUsed(), 0, "no WETH in any position");
        assertEq(locker.ethPumped(), 0, "nothing pumped");

        // The same steps without the exploit's final checks: pre-fund 1 ETH of WETH,
        // then provideLiquidity{value: 100 wei}(100e18).
        e.fluid().mint(address(locker), e.SUP_AMOUNT());
        e.ownerActor().skipPump{value: e.PRELOAD_ETH() + e.DUST_ETH()}(e.PRELOAD_ETH(), e.DUST_ETH(), e.SUP_AMOUNT());

        assertEq(locker.ethPumped(), 1, "1% of the 100 wei call is pumped");
        assertEq(npm.lastWethUsed(), 99, "position gets only the call's 99 unpumped wei");
        assertEq(weth.balanceOf(address(locker)), e.PRELOAD_ETH(), "pre-funded WETH is not LPd");
        // Every wei in the position was paid for with the 1% pump: LP = 99 x pump.
        assertEq(
            npm.lastWethUsed() * locker.BP_PUMP_RATIO(),
            locker.ethPumped() * (locker.BP_DENOMINATOR() - locker.BP_PUMP_RATIO()),
            "LP / pump ratio is 99:1"
        );
        console2.log("patched: WETH pumped", locker.ethPumped());
        console2.log("patched: WETH in position", npm.lastWethUsed());
        console2.log("patched: WETH left in locker", weth.balanceOf(address(locker)));
    }

    /// An honest provideLiquidity still works: 1% of the ETH sent is pumped and the other
    /// 99% plus the SUP amount go into the position; only the locker owner may call it.
    function test_patched_provideLiquidityPumpsOnePercent() public {
        MockERC20 fluid = new MockERC20("Fluid", "FLUID");
        MockWETH weth = new MockWETH();
        MockNPM npm = new MockNPM(weth, fluid);
        MockSwapRouter router = new MockSwapRouter(weth, fluid);
        FluidLocker locker = new FluidLocker(fluid, npm, router, address(this));
        fluid.mint(address(locker), 100 ether);

        locker.provideLiquidity{value: 1 ether}(100 ether);

        assertEq(locker.ethPumped(), 0.01 ether, "1% pumped");
        assertEq(router.totalWethPumped(), 0.01 ether, "router received the pump");
        assertEq(npm.lastWethUsed(), 0.99 ether, "99% of the ETH in the position");
        assertEq(npm.lastFluidUsed(), 100 ether, "SUP side in the position");
        assertEq(npm.ownerOf(1), address(locker), "position owned by the locker");
        assertEq(locker.activePositionCount(), 1, "position counted");
        assertEq(weth.balanceOf(address(locker)), 0, "no WETH left behind");

        vm.prank(address(0xBEEF));
        vm.expectRevert(FluidLocker.NOT_OWNER.selector);
        locker.provideLiquidity{value: 0}(0);
    }
}

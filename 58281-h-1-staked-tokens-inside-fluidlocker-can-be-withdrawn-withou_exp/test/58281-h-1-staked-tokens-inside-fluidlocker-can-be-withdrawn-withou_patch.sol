// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FluidLocker.provideLiquidity
// reverts with INSUFFICIENT_AVAILABLE_BALANCE when supAmount exceeds getAvailableBalance(),
// the fix Superfluid shipped in superfluid-finance/fluid#26. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58281-h-1-staked-tokens-inside-fluidlocker-can-be-withdrawn-withou.sol";

// Patch verification for finding 58281 (Superfluid Locker H-1: staked FLUID can be
// LP'd and withdrawn without unstake). The control (the attack succeeds on the original
// code) is the PoC's own test, test/58281-h-1-staked-tokens-inside-fluidlocker-can-be-withdrawn-withou_exp.sol.
//
// Run offline: forge test --offline -vv
contract FluidLockerPatchTest is Test {
    uint256 constant FUNDING = 100 ether;

    /// Same attack, patched locker: provideLiquidity refuses to use the staked FLUID, so
    /// the whole run (stake included) is rolled back and no phantom stake is created.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FluidLocker locker = e.locker();
        MockERC20 fluid = e.fluid();

        vm.expectRevert(FluidLocker.INSUFFICIENT_AVAILABLE_BALANCE.selector);
        e.run{value: 1 ether}();

        // No FLUID left for the owner, nothing is staked, no position was opened.
        assertEq(fluid.balanceOf(address(e.ownerActor())), 0, "owner got no FLUID");
        assertEq(locker.getStakedBalance(), 0, "no phantom stake");
        assertEq(locker.activePositionCount(), 0, "no LP position");
        assertEq(e.phantomStake(), 0, "exploit recorded nothing");
    }

    /// The protocol's own regression flow (fluid#26 testV2provideLiquidityWhileStaking):
    /// LP with staked FLUID reverts; after unstaking, the same tokens can be LP'd and the
    /// stake counter stays consistent with the locker's balance.
    function test_patched_provideLiquidityAfterUnstakeWorks() public {
        (FluidLocker locker, MockERC20 fluid, MockNPM npm) = _deployLocker();
        fluid.mint(address(locker), FUNDING);

        locker.stake(FUNDING);
        assertEq(locker.getAvailableBalance(), 0, "all staked");

        vm.expectRevert(FluidLocker.INSUFFICIENT_AVAILABLE_BALANCE.selector);
        locker.provideLiquidity{value: 1 ether}(FUNDING);

        locker.unstake(FUNDING);
        locker.provideLiquidity{value: 1 ether}(FUNDING);
        assertEq(locker.activePositionCount(), 1, "position opened");
        assertEq(fluid.balanceOf(address(npm)), FUNDING, "FLUID in the position");
        assertEq(locker.getStakedBalance(), 0, "nothing staked");

        // Tax-free exit returns the FLUID and the ETH to the owner.
        uint256 tokenId = npm.tokenOfOwnerByIndex(address(locker), 0);
        uint256 ethBefore = address(this).balance;
        locker.withdrawLiquidity(tokenId, npm.liquidityOf(tokenId), 0, 0);
        assertEq(fluid.balanceOf(address(this)), FUNDING, "owner gets the FLUID");
        assertEq(address(this).balance, ethBefore + 1 ether, "owner gets the ETH");
        assertEq(locker.activePositionCount(), 0, "position closed");
    }

    /// Partial stake: only the unstaked part can be LP'd; the staked part stays in the locker.
    function test_patched_provideLiquidityWithAvailablePartOnly() public {
        (FluidLocker locker, MockERC20 fluid, MockNPM npm) = _deployLocker();
        fluid.mint(address(locker), FUNDING);
        locker.stake(60 ether);

        vm.expectRevert(FluidLocker.INSUFFICIENT_AVAILABLE_BALANCE.selector);
        locker.provideLiquidity{value: 1 ether}(40 ether + 1);

        locker.provideLiquidity{value: 1 ether}(40 ether);
        assertEq(fluid.balanceOf(address(npm)), 40 ether, "40 FLUID in the position");
        assertEq(fluid.balanceOf(address(locker)), 60 ether, "staked FLUID stays");
        assertEq(locker.getStakedBalance(), 60 ether, "stake unchanged");
        assertEq(locker.getAvailableBalance(), 0, "available = balance - staked");
    }

    function _deployLocker() internal returns (FluidLocker locker, MockERC20 fluid, MockNPM npm) {
        fluid = new MockERC20("Fluid", "FLUID");
        MockWETH weth = new MockWETH();
        npm = new MockNPM(weth, fluid);
        locker = new FluidLocker(fluid, npm, address(this));
    }

    receive() external payable {}
}

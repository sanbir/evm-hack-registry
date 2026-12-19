// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy (patch/fix.diff): setMultiSwapper revokes the old swapper's
// rewardToken allowance and approves the new one, as Code4rena H-39 recommends
// (the ConvexTricryptoStrategy setter). Everything else is the vulnerable file,
// including Exploit.run.
import "../patch/src/test/27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co.sol";

// Patch verification for finding 27529 (AaveStrategy.setMultiSwapper drops the allowance).
// The control (compound breaks on the original code) is the PoC's own test,
// test/27529-h-39-aavestrategysol-changing-swapper-breaks-the-contract-co_exp.sol.
//
// Run offline: forge test --offline -vv
contract AaveStrategySwapperPatchTest is Test {
    /// Same run, patched strategy: the new swapper is approved, so compound succeeds
    /// and the exploit's check that it must revert fails. The run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        AaveStrategy s = exp.strategy();
        MockERC20 reward = exp.rewardToken();
        MockERC20 weth = exp.wrappedNative();

        vm.expectRevert(bytes("harm: compound must revert after swapper change"));
        exp.run();

        // Rolled back to the constructor state: 100 AAVE still on the strategy,
        // no WETH, allowance still on the original swapper.
        assertFalse(exp.compoundBroken());
        assertEq(reward.balanceOf(address(s)), exp.REWARDS(), "rewards unchanged");
        assertEq(weth.balanceOf(address(s)), 0, "no WETH");
        assertEq(address(s.swapper()), address(exp.oldSwapper()), "pointer unchanged");
        assertEq(reward.allowance(address(s), address(exp.oldSwapper())), type(uint256).max, "old still max");
        assertEq(reward.allowance(address(s), address(exp.newSwapper())), 0, "new still zero");

        // The same upgrade, from the owner, now compounds the 100 AAVE into 100 WETH.
        address next = address(exp.newSwapper());
        vm.prank(address(exp));
        s.setMultiSwapper(next);
        uint256 out = s.compound();
        assertEq(out, exp.REWARDS(), "compounded");
        assertEq(reward.balanceOf(address(s)), 0, "rewards spent");
        assertEq(weth.balanceOf(address(s)), exp.REWARDS(), "weth in");
        assertEq(address(s.swapper()), address(exp.newSwapper()), "pointer moved");
        assertEq(reward.allowance(address(s), address(exp.newSwapper())), type(uint256).max, "new max");
        assertEq(reward.allowance(address(s), address(exp.oldSwapper())), 0, "old revoked");
        console2.log("patched compound out");
        console2.log(out);
    }

    /// Honest flow: the constructor swapper still compounds, and an owner upgrade
    /// moves the allowance so the next compound uses the new swapper.
    function test_patched_swapperChangeStillCompounds() public {
        MockERC20 reward = new MockERC20("AAVE", "AAVE");
        MockERC20 weth = new MockERC20("WETH", "WETH");
        HonestSwapper oldSwap = new HonestSwapper();
        HonestSwapper newSwap = new HonestSwapper();
        AaveStrategy s = new AaveStrategy(reward, weth, address(oldSwap));

        reward.mint(address(s), 50 ether);
        uint256 first = s.compound();
        assertEq(first, 50 ether, "initial swapper");
        assertEq(weth.balanceOf(address(s)), 50 ether, "50 WETH");
        assertEq(reward.balanceOf(address(s)), 0, "rewards spent");
        assertEq(reward.allowance(address(s), address(oldSwap)), type(uint256).max, "constructor allowance");

        s.setMultiSwapper(address(newSwap));
        assertEq(address(s.swapper()), address(newSwap), "pointer");
        assertEq(reward.allowance(address(s), address(oldSwap)), 0, "old revoked");
        assertEq(reward.allowance(address(s), address(newSwap)), type(uint256).max, "new approved");

        reward.mint(address(s), 100 ether);
        uint256 second = s.compound();
        assertEq(second, 100 ether, "new swapper");
        assertEq(reward.balanceOf(address(s)), 0, "second rewards spent");
        assertEq(weth.balanceOf(address(s)), 150 ether, "50 + 100 WETH");

        address stranger = address(0xBEEF);
        vm.prank(stranger);
        vm.expectRevert(bytes("owner"));
        s.setMultiSwapper(address(oldSwap));
        assertEq(address(s.swapper()), address(newSwap), "onlyOwner holds");
        console2.log("honest compound first");
        console2.log(first);
        console2.log("honest compound second");
        console2.log(second);
    }
}

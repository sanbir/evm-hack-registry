// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _swapToVolt sets
// amountOutMin to amountIn. Everything else is the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers.sol";

// Patch verification for finding 55140 (public collectFees, amountOutMin 0).
// The control (the 4 are taken on the original code) is the PoC's own test,
// test/55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55140PatchTest is Test {
    /// Same run, patched manager: the router rejects amountOutMin of 4 ether,
    /// so the mint and the swap are rolled back and the caller receives nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeToken fee = e.fee();
        Volt volt = e.volt();
        PositionManager manager = e.manager();

        assertEq(fee.balanceOf(address(manager)), 0, "setup: manager empty");
        assertEq(fee.balanceOf(address(this)), 0, "setup: caller empty");
        assertEq(volt.balanceOf(address(manager)), 0, "setup: no volt");

        vm.expectRevert(bytes("min"));
        e.run();

        assertEq(fee.balanceOf(address(manager)), 0, "mint rolled back");
        assertEq(fee.balanceOf(address(this)), 0, "caller got nothing");
        assertEq(volt.balanceOf(address(manager)), 0, "no dust volt");
        assertEq(e.stolen(), 0, "stolen stays 0");
        assertEq(e.left(), 0, "left stays 0");

        // The 4 are already in the manager. collectFees reverts and they stay.
        fee.mint(address(manager), 4 ether);
        vm.expectRevert(bytes("min"));
        manager.collectFees();
        assertEq(fee.balanceOf(address(manager)), 4 ether, "4 stayed");
        assertEq(fee.balanceOf(address(this)), 0, "caller still empty");
        assertEq(volt.balanceOf(address(manager)), 0, "still no volt");
        console2.log("patched collectFees reverted; manager fee balance");
        console2.log(fee.balanceOf(address(manager)));
    }

    /// An empty collect is a no-op. A 1-wei balance meets this router's only fill
    /// (amountOutMin of 1). Two wei does not, and those two stay in the manager.
    function test_patched_floorMetSwapStillCollects() public {
        FeeToken fee = new FeeToken();
        Volt volt = new Volt();
        Router router = new Router();
        PositionManager manager = new PositionManager(fee, volt, router);

        manager.collectFees();
        assertEq(fee.balanceOf(address(manager)), 0, "empty collect");
        assertEq(volt.balanceOf(address(manager)), 0, "no volt on empty");
        assertEq(fee.balanceOf(address(this)), 0, "caller untouched");

        fee.mint(address(manager), 1);
        manager.collectFees();
        assertEq(fee.balanceOf(address(manager)), 0, "1 wei fee swapped");
        assertEq(fee.balanceOf(address(this)), 1, "caller received the 1 wei fill");
        assertEq(volt.balanceOf(address(manager)), 1, "manager received 1 wei VOLT");

        fee.mint(address(manager), 2);
        vm.expectRevert(bytes("min"));
        manager.collectFees();
        assertEq(fee.balanceOf(address(manager)), 2, "2 wei stayed");
        assertEq(fee.balanceOf(address(this)), 1, "caller did not receive the 2");
        assertEq(volt.balanceOf(address(manager)), 1, "no extra volt");
        console2.log("1 wei collected; 2 wei kept");
    }
}

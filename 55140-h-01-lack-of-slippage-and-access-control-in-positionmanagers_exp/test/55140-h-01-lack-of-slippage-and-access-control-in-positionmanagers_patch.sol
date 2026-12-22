// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the zero-argument public
// collectFees() is removed; collectFees(amountOutMin) and collectFixed are owner-only, and
// _swapToVolt passes the caller's amountOutMin to the router. The Exploit is the vulnerable
// one, sending the same collectFees() calldata through ICollectFees.
import "../patch/src/test/55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers.sol";

/// A fairly priced router with the same `swap` selector as the PoC's Router: it keeps the
/// fee tokens, mints `amountIn * voltPerFee / 1e18` VOLT to the payer and reverts with "min"
/// when that is below `amountOutMin`. Its address is cast to `Router` for the manager.
contract FairRouter {
    uint256 public immutable voltPerFee;

    constructor(uint256 _voltPerFee) {
        voltPerFee = _voltPerFee;
    }

    function swap(address tokenIn, uint256 amountIn, uint256 amountOutMin, address, Volt volt) external {
        uint256 out = amountIn * voltPerFee / 1e18;
        require(out >= amountOutMin, "min");
        require(FeeToken(tokenIn).transferFrom(msg.sender, address(this), amountIn), "in");
        volt.mint(msg.sender, out);
    }
}

// Patch verification for finding 55140 (public collectFees, amountOutMin 0).
// The control (the 4 are taken on the original code) is the PoC's own test,
// test/55140-h-01-lack-of-slippage-and-access-control-in-positionmanagers_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55140PatchTest is Test {
    address internal constant OUTSIDER = address(0xBEEF);

    /// Same run, patched manager: the zero-argument collectFees() no longer exists, so the
    /// call reverts with empty data, the mint rolls back and the caller receives nothing.
    /// With 4 ether already in the manager, neither the old selector nor the new owner-only
    /// functions let a non-owner move them.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeToken fee = e.fee();
        Volt volt = e.volt();
        PositionManager manager = e.manager();

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(fee.balanceOf(address(manager)), 0, "mint rolled back");
        assertEq(fee.balanceOf(address(this)), 0, "caller got nothing");
        assertEq(volt.balanceOf(address(manager)), 0, "no dust volt");
        assertEq(e.stolen(), 0, "stolen stays 0");

        fee.mint(address(manager), 4 ether);

        vm.expectRevert(bytes(""));
        ICollectFees(address(manager)).collectFees();

        vm.prank(OUTSIDER);
        vm.expectRevert(bytes("owner"));
        manager.collectFees(0);

        vm.prank(OUTSIDER);
        vm.expectRevert(bytes("owner"));
        manager.collectFixed(0);

        assertEq(fee.balanceOf(address(manager)), 4 ether, "4 stayed in the manager");
        assertEq(fee.balanceOf(OUTSIDER), 0, "outsider got nothing");
        assertEq(volt.balanceOf(address(manager)), 0, "still no volt");
        console2.log("manager fee balance after blocked calls", fee.balanceOf(address(manager)));
    }

    /// Honest collection: the owner swaps the full 4 ether through a fairly priced router
    /// (1 fee = 2.5 VOLT) with a floor in VOLT units; a floor above the fair output reverts
    /// and leaves the fees in place; the PoC's 1-wei router is refused at the owner's floor.
    function test_patched_ownerCollectsWithMinOut() public {
        FeeToken fee = new FeeToken();
        Volt volt = new Volt();
        FairRouter fair = new FairRouter(2.5e18);
        PositionManager manager = new PositionManager(fee, volt, Router(address(fair)));
        assertEq(manager.owner(), address(this), "deployer is owner");

        fee.mint(address(manager), 4 ether);
        manager.collectFees(9.9 ether);
        assertEq(fee.balanceOf(address(manager)), 0, "fees swapped");
        assertEq(fee.balanceOf(address(fair)), 4 ether, "router holds the 4 fee tokens");
        assertEq(fee.balanceOf(address(this)), 0, "owner did not pocket fees");
        assertEq(volt.balanceOf(address(manager)), 10 ether, "manager received 10 VOLT");

        fee.mint(address(manager), 4 ether);
        vm.expectRevert(bytes("min"));
        manager.collectFees(10.1 ether);
        assertEq(fee.balanceOf(address(manager)), 4 ether, "fees kept on a bad price");
        assertEq(volt.balanceOf(address(manager)), 10 ether, "no extra VOLT");

        // The PoC's router fills at 1 wei of VOLT; an honest floor refuses that fill.
        Router dust = new Router();
        PositionManager m2 = new PositionManager(fee, volt, dust);
        fee.mint(address(m2), 4 ether);
        vm.expectRevert(bytes("min"));
        m2.collectFees(9.9 ether);
        assertEq(fee.balanceOf(address(m2)), 4 ether, "4 kept against the 1-wei router");

        console2.log("owner collect: manager VOLT", volt.balanceOf(address(manager)));
    }
}

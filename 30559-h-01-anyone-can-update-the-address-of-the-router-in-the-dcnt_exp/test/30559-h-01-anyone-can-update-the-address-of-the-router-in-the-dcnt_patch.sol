// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DcntEth.setRouter is
// onlyOwner, the fix Decent shipped in decent-bridge commit 8f9e3a6. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt.sol";

// Patch verification for finding 30559 (Decent H-01, permissionless DcntEth.setRouter).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/30559-h-01-anyone-can-update-the-address-of-the-router-in-the-dcnt_exp.sol.
//
// Run offline: forge test --offline -vv
contract DcntEthSetRouterPatchTest is Test {
    /// Same attack, patched DcntEth: the attacker's setRouter call reverts, so it never
    /// becomes the router, mints nothing and redeems nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DcntEth dcnt = e.dcnt();
        MockWETH weth = e.weth();
        DecentEthRouter router = e.router();
        assertEq(dcnt.owner(), address(e), "setup: deployer owns DcntEth");
        assertEq(dcnt.router(), address(router), "setup: legitimate router");
        assertEq(weth.balanceOf(address(router)), 100 ether, "setup: LP reserves");

        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        e.run();

        // The LP reserves stay in the router and the router address is unchanged.
        assertEq(weth.balanceOf(address(router)), 100 ether, "reserves intact");
        assertEq(weth.balanceOf(address(e.attacker())), 0, "attacker got no WETH");
        assertEq(dcnt.balanceOf(address(e.attacker())), 0, "no DcntEth minted to attacker");
        assertEq(dcnt.router(), address(router), "router not hijacked");

        // A direct call from any other account is rejected too.
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        dcnt.setRouter(address(0xBEEF));
    }

    /// The owner can still (re)configure the router, and the router can still mint/burn:
    /// add liquidity mints DcntEth to the router, and redeem pays WETH 1:1 for backed DcntEth.
    function test_patched_ownerSetsRouterAndLiquidityWorks() public {
        MockWETH weth = new MockWETH();
        DcntEth dcnt = new DcntEth();
        DecentEthRouter router = new DecentEthRouter(payable(address(weth)), address(dcnt));
        assertEq(dcnt.owner(), address(this), "deployer is owner");

        dcnt.setRouter(address(router));
        assertEq(dcnt.router(), address(router), "owner set the router");

        // An LP adds 10 WETH: the router holds the WETH and 10 DcntEth.
        address lp = address(0xA11CE);
        weth.mint(lp, 10 ether);
        vm.startPrank(lp);
        weth.approve(address(router), 10 ether);
        router.addLiquidityWeth(10 ether);
        vm.stopPrank();
        assertEq(weth.balanceOf(address(router)), 10 ether, "router holds WETH");
        assertEq(dcnt.balanceOf(address(router)), 10 ether, "router minted DcntEth to itself");

        // A user holding 4 backed DcntEth redeems them for 4 WETH.
        address user = address(0xB0B);
        vm.prank(address(router));
        dcnt.transfer(user, 4 ether);
        vm.startPrank(user);
        dcnt.approve(address(router), 4 ether);
        router.redeemWeth(4 ether);
        vm.stopPrank();
        assertEq(weth.balanceOf(user), 4 ether, "user redeemed 4 WETH");
        assertEq(weth.balanceOf(address(router)), 6 ether, "router keeps 6 WETH");

        // The router can still burn; the owner can move the router role to a new router.
        vm.prank(address(router));
        dcnt.burn(address(router), 4 ether);
        assertEq(dcnt.balanceOf(address(router)), 6 ether, "router burned its DcntEth");

        DecentEthRouter router2 = new DecentEthRouter(payable(address(weth)), address(dcnt));
        dcnt.setRouter(address(router2));
        assertEq(dcnt.router(), address(router2), "owner moved the router role");
        vm.prank(address(router));
        vm.expectRevert();
        dcnt.mint(address(router), 1 ether);
    }
}

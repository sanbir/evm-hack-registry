// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Adapter.swapExactInputSingle
// approves the router for amountIn, the change Mugen shipped in Products commit
// 6deaed349c. Everything else is byte-for-byte the vulnerable file, including
// AdapterFixed and the Exploit.
import "../patch/src/test/20423-h-02-malicious-user-can-easily-make-the-protocol-revert-on-e.sol";

// Patch verification for finding 20423 (balanceOf approval leaves 1 wei and bricks USDT).
// The control (the second swap reverts on the original code) is the PoC's own test,
// test/20423-h-02-malicious-user-can-easily-make-the-protocol-revert-on-e_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding20423PatchTest is Test {
    /// Same run, patched adapter: the router is approved for 1 USDT, the pull leaves
    /// allowance 0, and the run's check for a 1 wei leftover reverts. Replaying that
    /// sequence so it commits, the victim's 1,000 USDT swap then succeeds.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usdt usdt = e.usdt();
        Adapter adapter = e.adapter();
        Router router = e.router();
        Victim victim = e.victim();

        vm.expectRevert(bytes("1 wei left"));
        e.run();

        assertEq(usdt.allowance(address(adapter), address(router)), 0, "allowance rolled back");
        assertEq(usdt.balanceOf(address(adapter)), 0, "dust rolled back");
        assertEq(usdt.balanceOf(address(router)), 0, "router pulled nothing");
        assertEq(usdt.balanceOf(address(victim)), 0, "victim never funded");
        assertFalse(e.secondReverted(), "second swap never ran");

        vm.startPrank(address(e));
        usdt.mint(address(e), 1);
        usdt.transfer(address(adapter), 1);
        usdt.mint(address(e), 1 ether);
        usdt.approve(address(adapter), 1 ether);
        adapter.swapExactInputSingle(1 ether);
        vm.stopPrank();

        assertEq(usdt.allowance(address(adapter), address(router)), 0, "allowance back to 0");
        assertEq(usdt.balanceOf(address(adapter)), 1, "dust stays, not approved");
        assertEq(usdt.balanceOf(address(router)), 1 ether, "first swap pulled");

        vm.prank(address(e));
        usdt.mint(address(victim), 1000 ether);
        victim.swap(1000 ether);

        assertEq(usdt.balanceOf(address(victim)), 0, "victim 1000 moved");
        assertEq(usdt.balanceOf(address(router)), 1001 ether, "both inputs pulled");
        assertEq(usdt.allowance(address(adapter), address(router)), 0, "allowance still 0");
        console2.log("patched allowance after dusted swap");
        console2.log(usdt.allowance(address(adapter), address(router)));
        console2.log("router USDT after victim swap");
        console2.log(usdt.balanceOf(address(router)));
    }

    /// An honest caller can swap twice. A 1 wei donation before the first swap does
    /// not leave a stuck allowance, and the second swap still pulls its input.
    function test_patched_secondSwapSucceedsAfterDust() public {
        Usdt usdt = new Usdt();
        Router router = new Router(usdt);
        Adapter adapter = new Adapter(usdt, router);

        usdt.mint(address(this), 5 ether);
        usdt.approve(address(adapter), 5 ether);
        adapter.swapExactInputSingle(5 ether);
        assertEq(usdt.allowance(address(adapter), address(router)), 0, "clean allowance");
        assertEq(usdt.balanceOf(address(router)), 5 ether, "first input");
        assertEq(usdt.balanceOf(address(adapter)), 0, "adapter empty");

        usdt.mint(address(this), 1);
        usdt.transfer(address(adapter), 1);
        usdt.mint(address(this), 1 ether);
        usdt.approve(address(adapter), 1 ether);
        adapter.swapExactInputSingle(1 ether);
        assertEq(usdt.allowance(address(adapter), address(router)), 0, "dust did not stick");
        assertEq(usdt.balanceOf(address(adapter)), 1, "dust remains");

        usdt.mint(address(this), 1000 ether);
        usdt.approve(address(adapter), 1000 ether);
        adapter.swapExactInputSingle(1000 ether);
        assertEq(usdt.allowance(address(adapter), address(router)), 0, "still clear");
        assertEq(usdt.balanceOf(address(router)), 1006 ether, "5 + 1 + 1000");
        assertEq(usdt.balanceOf(address(this)), 0, "caller spent the inputs");
        console2.log("honest router USDT");
        console2.log(usdt.balanceOf(address(router)));
    }
}

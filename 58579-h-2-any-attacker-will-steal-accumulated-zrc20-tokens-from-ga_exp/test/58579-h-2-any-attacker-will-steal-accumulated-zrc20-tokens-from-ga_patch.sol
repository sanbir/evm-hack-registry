// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): withdrawToNativeChain now
// requires msg.value >= amount when zrc20 == ETH_ADDRESS, the check DODO shipped in
// omni-chain-contracts PR #32 (commit c12660f). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58579-h-2-any-attacker-will-steal-accumulated-zrc20-tokens-from-ga.sol";

// Patch verification for finding 58579 (DODO GatewayTransferNative ETH-placeholder drain).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58579-h-2-any-attacker-will-steal-accumulated-zrc20-tokens-from-ga_exp.sol.
//
// Run offline: forge test --offline -vv
contract DodoNativeBypassPatchTest is Test {
    /// Same attack, patched gateway: claiming 100e18 of native input with value:0 reverts,
    /// so the accumulated USDC.Z never leaves the gateway.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 usdc = e.usdc();
        GatewayTransferNative gw = e.gateway();
        address recv = address(e.attackerRecv());
        assertEq(usdc.balanceOf(address(gw)), 100 ether, "setup: accumulated USDC.Z");

        vm.expectRevert(bytes("INSUFFICIENT AMOUNT: ETH NOT ENOUGH"));
        e.run();

        assertEq(usdc.balanceOf(address(gw)), 100 ether, "gateway keeps its 100 USDC.Z");
        assertEq(usdc.balanceOf(recv), 0, "attacker receiver got nothing");
        assertEq(e.stolen(), 0, "nothing stolen");
        emit log_named_decimal_uint("patched: gateway USDC.Z after attack", usdc.balanceOf(address(gw)), 18);
    }

    /// Underpaying the native placeholder by even 1 wei is rejected; paying the claimed
    /// amount in full is accepted and the native value stays on the gateway.
    function test_patched_nativePathRequiresFullValue() public {
        Exploit e = new Exploit();
        MockERC20 usdc = e.usdc();
        GatewayTransferNative gw = e.gateway();
        address eth = gw.ETH_ADDRESS();
        address user = makeAddr("user");
        vm.deal(user, 10 ether);

        vm.prank(user);
        vm.expectRevert(bytes("INSUFFICIENT AMOUNT: ETH NOT ENOUGH"));
        gw.withdrawToNativeChain{value: 10 ether - 1}(eth, 10 ether, address(usdc), user);

        vm.prank(user);
        gw.withdrawToNativeChain{value: 10 ether}(eth, 10 ether, address(usdc), user);
        assertEq(address(gw).balance, 10 ether, "native input is now held by the gateway");
        assertEq(user.balance, 0, "user paid the full claimed amount");
        assertEq(usdc.balanceOf(user), 10 ether, "withdrawal of the paid amount executes");
    }

    /// The ZRC20 path is unchanged: an approved deposit is pulled with transferFrom and
    /// withdrawn to the receiver; the gateway's other inventory is untouched.
    function test_patched_zrc20PathStillWorks() public {
        Exploit e = new Exploit();
        MockERC20 usdc = e.usdc();
        GatewayTransferNative gw = e.gateway();
        address user = makeAddr("user");
        address receiver = makeAddr("receiver");
        usdc.mint(user, 5 ether);

        vm.startPrank(user);
        usdc.approve(address(gw), 5 ether);
        gw.withdrawToNativeChain(address(usdc), 5 ether, address(usdc), receiver);
        vm.stopPrank();

        assertEq(usdc.balanceOf(user), 0, "user deposit pulled");
        assertEq(usdc.balanceOf(receiver), 5 ether, "receiver gets the deposit");
        assertEq(usdc.balanceOf(address(gw)), 100 ether, "gateway inventory unchanged");
    }
}

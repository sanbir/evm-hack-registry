// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): on the empty-swapData path
// GatewayTransferNative._doMixSwap now requires the deposited token to be the target
// token, the check DODO shipped in omni-chain-contracts PR #33. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58580-h-3-attacker-can-steal-an-high-value-token-due-to-lack-of-sw.sol";

// Patch verification for finding 58580 (empty swapData pays a different, high-value token 1:1).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58580-h-3-attacker-can-steal-an-high-value-token-due-to-lack-of-sw_exp.sol.
//
// Run offline: forge test --offline -vv
contract DodoEmptySwapDataPatchTest is Test {
    /// Same attack, patched gateway: depositing AVAX.Z with empty swapData and an
    /// ETH.ARB.Z target reverts, so no ETH.ARB.Z leaves the gateway.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 eth = e.eth();
        MockERC20 avax = e.avax();
        address gateway = address(e.gateway());
        address recv = address(e.attackerRecv());
        assertEq(eth.balanceOf(gateway), 2000 ether, "setup: gateway inventory");

        vm.expectRevert(bytes("INVALID_TOKEN_AMOUNT: TOKEN_NOT_MATCH"));
        e.run();

        // The gateway keeps its whole ETH.ARB.Z inventory; the attacker gets nothing.
        assertEq(eth.balanceOf(gateway), 2000 ether, "gateway ETH.ARB.Z intact");
        assertEq(eth.balanceOf(recv), 0, "receiver got no ETH.ARB.Z");
        assertEq(e.stolen(), 0, "nothing stolen");
        // The AVAX.Z deposit was rolled back too.
        assertEq(avax.balanceOf(address(e)), 100 ether, "attacker keeps its AVAX.Z");
        assertEq(avax.balanceOf(gateway), 0, "no AVAX.Z parked on the gateway");
    }

    /// Empty swapData still works when no swap is needed: depositing the target token
    /// itself withdraws the same amount 1:1.
    function test_patched_sameTokenWithdrawWithoutSwap() public {
        Exploit e = new Exploit();
        MockERC20 eth = e.eth();
        GatewayTransferNative gateway = e.gateway();
        address user = address(0xBEEF);
        eth.mint(address(this), 10 ether);
        eth.approve(address(gateway), 10 ether);

        gateway.withdrawToNativeChain(address(eth), 10 ether, address(eth), "", user);

        assertEq(eth.balanceOf(user), 10 ether, "user receives the same token 1:1");
        assertEq(eth.balanceOf(address(this)), 0, "deposit taken");
        assertEq(eth.balanceOf(address(gateway)), 2000 ether, "gateway inventory unchanged");
    }

    /// A real swap (non-empty swapData) between different tokens still goes through the router.
    function test_patched_swapPathStillWorks() public {
        Exploit e = new Exploit();
        MockERC20 eth = e.eth();
        MockERC20 avax = e.avax();
        GatewayTransferNative gateway = e.gateway();
        address router = address(e.swapRouter());
        eth.mint(router, 50 ether);
        avax.mint(address(this), 10 ether);
        avax.approve(address(gateway), 10 ether);

        gateway.withdrawToNativeChain(address(avax), 10 ether, address(eth), hex"01", address(this));

        assertEq(eth.balanceOf(address(this)), 10 ether, "swapped ETH.ARB.Z received");
        assertEq(avax.balanceOf(router), 10 ether, "AVAX.Z went to the router");
        assertEq(eth.balanceOf(address(gateway)), 2000 ether, "gateway inventory unchanged");
    }
}

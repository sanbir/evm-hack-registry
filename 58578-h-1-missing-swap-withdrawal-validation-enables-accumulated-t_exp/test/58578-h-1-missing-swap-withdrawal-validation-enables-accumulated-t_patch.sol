// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GatewayCrossChain.onCall
// requires the swap output token to be the withdrawal token
// (require(toToken == targetZRC20, "INVALID_TOKEN_ADDRESS: TOKEN_NOT_MATCH")) before it
// swaps, the check DODO shipped in omni-chain-contracts commit 727f3c0 (PR 33).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import "../patch/src/test/58578-h-1-missing-swap-withdrawal-validation-enables-accumulated-t.sol";

// Patch verification for finding 58578 (swap output token != withdrawal token).
// The control (the attack drains the gateway on the original code) is the PoC's own test,
// test/58578-h-1-missing-swap-withdrawal-validation-enables-accumulated-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract DodoSwapTargetMismatchPatchTest is Test {
    /// Same attack, patched gateway: the BTC->USDC swap with an ETH withdrawal target is
    /// rejected, so the gateway keeps all of its accumulated ETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 eth = e.eth();
        MockERC20 btc = e.btc();
        MockERC20 usdc = e.usdc();
        GatewayCrossChain gateway = e.gateway();
        address recv = address(e.attackerRecv());
        assertEq(eth.balanceOf(address(gateway)), 1000 ether, "setup: accumulated ETH");

        vm.expectRevert(bytes("INVALID_TOKEN_ADDRESS: TOKEN_NOT_MATCH"));
        e.run();

        // Nothing moved: no ETH left the gateway, the attacker kept its BTC, no USDC was swapped in.
        assertEq(eth.balanceOf(recv), 0, "attacker receiver got no ETH");
        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(eth.balanceOf(address(gateway)), 1000 ether, "gateway keeps 1000 ETH");
        assertEq(btc.balanceOf(address(e)), 1 ether, "attacker keeps its BTC");
        assertEq(usdc.balanceOf(address(gateway)), 0, "no swap happened");

        // The mismatched call made directly against the gateway is rejected the same way.
        btc.mint(address(this), 1 ether);
        btc.approve(address(gateway), 1 ether);
        vm.expectRevert(bytes("INVALID_TOKEN_ADDRESS: TOKEN_NOT_MATCH"));
        gateway.onCall(address(btc), 1 ether, address(usdc), address(eth), recv);
        assertEq(eth.balanceOf(address(gateway)), 1000 ether, "still 1000 ETH");
    }

    /// The patched gateway still serves honest cross-chain swaps: when the swap output is
    /// the withdrawal token, the receiver gets the swap output and the gateway's
    /// accumulated balance is untouched.
    function test_patched_matchingSwapAndWithdrawStillWorks() public {
        Exploit e = new Exploit();
        MockERC20 btc = e.btc();
        MockERC20 usdc = e.usdc();
        MockERC20 eth = e.eth();
        GatewayCrossChain gateway = e.gateway();
        address user = address(0xBEEF);

        // BTC -> ETH, withdraw ETH (the router needs ETH inventory for the swap).
        eth.mint(address(e.swapRouter()), 10 ether);
        btc.mint(address(this), 2 ether);
        btc.approve(address(gateway), 2 ether);
        gateway.onCall(address(btc), 2 ether, address(eth), address(eth), user);
        assertEq(eth.balanceOf(user), 2 ether, "receiver gets the ETH swap output");
        assertEq(eth.balanceOf(address(gateway)), 1000 ether, "accumulated ETH untouched");
        assertEq(btc.balanceOf(address(gateway)), 0, "input passed on to the router");

        // BTC -> USDC, withdraw USDC.
        btc.mint(address(this), 3 ether);
        btc.approve(address(gateway), 3 ether);
        gateway.onCall(address(btc), 3 ether, address(usdc), address(usdc), user);
        assertEq(usdc.balanceOf(user), 3 ether, "receiver gets the USDC swap output");
        assertEq(usdc.balanceOf(address(gateway)), 0, "no USDC stranded on the gateway");
        assertEq(eth.balanceOf(address(gateway)), 1000 ether, "accumulated ETH still untouched");
    }
}

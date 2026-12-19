// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CollectionShutdown
// stores quorumVotes as uint256 and assigns the half-supply quorum in start()
// and execute() without a uint88 cast. Everything else is the vulnerable file,
// including CollectionShutdownFixed and the Exploit run.
import "../patch/src/test/41741-h-3-quorum-overflow-in-collectionshutdown-leads-to-complete.sol";

// Patch verification for finding 41741 (uint88 quorum wrap in CollectionShutdown).
// The control (the wrap pays 20646 ether on the original code) is the PoC's own test,
// test/41741-h-3-quorum-overflow-in-collectionshutdown-leads-to-complete_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding41741PatchTest is Test {
    uint256 internal constant SUPPLY = 0.6190 ether * 10 ** 9;
    uint256 internal constant FULL_QUORUM = 309500000000000000000000000;

    /// Same attack, patched shutdown: the quorum is the real half supply, so the
    /// run's check for the wrapped value fails and the 30000 ether pot stays put.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.eth().balanceOf(address(e.shutdown())), 30000 ether, "setup pot");

        vm.expectRevert(bytes("wrapped"));
        e.run();

        assertEq(e.paid(), 0, "no payout recorded");
        assertEq(e.eth().balanceOf(address(e)), 0, "attacker");
        assertEq(e.eth().balanceOf(address(e.shutdown())), 30000 ether, "pot intact");
        assertEq(e.shutdown().quorumVotes(), 0, "shutdown rolled back");
        console2.log("patched exploit blocked, pot");
        console2.log(e.eth().balanceOf(address(e.shutdown())));
    }

    /// The same supply that used to wrap now stores the full quorum and pays the
    /// 1 ether sale. A small supply that always fit still pays that same 1 ether.
    function test_patched_fullQuorumPaysTheSale() public {
        (CollectionShutdown shutdown, Eth eth, uint256 paid) = _shutdownAndClaim(SUPPLY);
        assertEq(shutdown.quorumVotes(), FULL_QUORUM, "full quorum");
        assertEq(paid, 1 ether, "fair share of the sale");
        assertEq(eth.balanceOf(address(this)), 1 ether, "claimant");
        assertEq(eth.balanceOf(address(shutdown)), 29999 ether, "pot remains");
        assertTrue(shutdown.liquidated(), "executed");
        console2.log("patched full quorum");
        console2.log(shutdown.quorumVotes());
        console2.log("patched paid");
        console2.log(paid);

        (CollectionShutdown small, Eth smallEth, uint256 smallPaid) = _shutdownAndClaim(2 ether);
        assertEq(small.quorumVotes(), 1 ether, "small quorum is half the supply");
        assertEq(smallPaid, 1 ether, "small supply fair share");
        assertEq(smallEth.balanceOf(address(this)), 1 ether, "small claimant");
        assertEq(smallEth.balanceOf(address(small)), 29999 ether, "small pot");
    }

    function _shutdownAndClaim(uint256 supply)
        internal
        returns (CollectionShutdown shutdown, Eth eth, uint256 paid)
    {
        eth = new Eth();
        CollectionToken token = new CollectionToken();
        shutdown = new CollectionShutdown(token, eth);
        token.mint(address(this), supply);
        eth.mint(address(shutdown), 30000 ether);
        token.approve(address(shutdown), supply);
        shutdown.start(address(token));
        shutdown.execute(address(token));
        paid = shutdown.claim(address(token), address(this));
    }
}

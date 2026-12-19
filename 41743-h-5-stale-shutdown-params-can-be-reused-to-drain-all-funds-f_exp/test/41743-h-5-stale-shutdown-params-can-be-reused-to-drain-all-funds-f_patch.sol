// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched CollectionShutdown (patch/fix.diff): start() clears availableClaim,
// sweeperPool and canExecute before storing the new vote. The Exploit and its
// run() are otherwise the vulnerable file.
import "../patch/src/test/41743-h-5-stale-shutdown-params-can-be-reused-to-drain-all-funds-f.sol";

// The control (the 1100 ETH payout on the original code) is the PoC's own test,
// test/41743-h-5-stale-shutdown-params-can-be-reused-to-drain-all-funds-f_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41743PatchTest is Test {
    /// Same run, patched shutdown: start() drops the 100 ether sale, so run()
    /// reverts on its stale-claim check and the 1100 ETH stays put.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Erc20 eth = e.eth();
        CollectionShutdown shutdown = e.shutdown();

        assertEq(eth.balanceOf(address(shutdown)), 1100 ether, "seeded");
        assertEq(eth.balanceOf(address(e)), 0, "attacker starts empty");

        vm.expectRevert(bytes("stale"));
        e.run();

        assertEq(eth.balanceOf(address(shutdown)), 1100 ether, "kept");
        assertEq(eth.balanceOf(address(e)), 0, "none");
        assertEq(shutdown.lastPayout(), 0, "no payout");
        console2.log("patched shutdown balance");
        console2.log(eth.balanceOf(address(shutdown)));
    }

    /// A holder of the current collection token is paid the recorded sale.
    /// Restarting the shutdown clears that sale, so a later claim reverts and
    /// the remaining ETH stays in the contract.
    function test_patched_recordedSalePaysThenRestartClearsIt() public {
        Erc20 eth = new Erc20("ETH");
        Erc20 oldToken = new Erc20("COLL");
        Locker locker = new Locker();
        CollectionShutdown shutdown = new CollectionShutdown(locker, eth);
        address collection = address(0xC011EC);
        address honest = address(0xB0B);

        eth.mint(address(shutdown), 1100 ether);
        oldToken.mint(address(shutdown), 1 ether);
        oldToken.mint(honest, 1 ether);
        shutdown.seed(collection, oldToken, address(this));

        vm.startPrank(honest);
        oldToken.approve(address(shutdown), 1 ether);
        shutdown.voteAndClaim(collection);
        vm.stopPrank();

        assertEq(shutdown.lastPayout(), 100 ether, "recorded sale");
        assertEq(eth.balanceOf(honest), 100 ether, "honest paid");
        assertEq(eth.balanceOf(address(shutdown)), 1000 ether, "rest stays");
        assertEq(shutdown.collectionParams(collection).availableClaim, 100 ether, "sale still stored");
        assertEq(shutdown.collectionParams(collection).sweeperPool, address(0x1), "sweeper still set");

        shutdown.reclaimVote(collection);
        assertEq(uint256(shutdown.collectionParams(collection).shutdownVotes), 0, "votes cleared");

        locker.createCollection();
        locker.mint(address(this), 1 ether);
        Erc20 fresh = locker.collectionToken(collection);
        fresh.approve(address(shutdown), 1 ether);
        shutdown.start(collection);

        CollectionShutdown.CollectionShutdownParams memory p = shutdown.collectionParams(collection);
        assertEq(address(p.collectionToken), address(fresh), "new token");
        assertEq(uint256(p.quorumVotes), 0.5 ether, "quorum from 1 ether supply");
        assertEq(uint256(p.shutdownVotes), 1 ether, "new vote stored");
        assertTrue(p.canExecute, "new quorum met");
        assertEq(p.availableClaim, 0, "sale cleared");
        assertEq(p.sweeperPool, address(0), "sweeper cleared");

        locker.mint(address(this), 11 ether);
        fresh.approve(address(shutdown), 11 ether);
        vm.expectRevert(bytes("ShutdownNotExecuted"));
        shutdown.voteAndClaim(collection);

        assertEq(eth.balanceOf(address(shutdown)), 1000 ether, "remainder kept");
        assertEq(eth.balanceOf(address(this)), 0, "restart paid nothing");
        assertEq(shutdown.lastPayout(), 100 ether, "last payout is the honest claim");
        console2.log("honest claim");
        console2.log(eth.balanceOf(honest));
        console2.log("left after restart");
        console2.log(eth.balanceOf(address(shutdown)));
    }

    /// A first shutdown, with no previous sale, records the voter's tokens and a
    /// quorum of half the supply, and leaves the claim and sweeper empty.
    function test_patched_freshStartRecordsTheNewVote() public {
        Erc20 eth = new Erc20("ETH");
        Locker locker = new Locker();
        CollectionShutdown shutdown = new CollectionShutdown(locker, eth);
        address collection = address(0xC011EC);

        locker.createCollection();
        locker.mint(address(this), 2 ether);
        Erc20 token = locker.collectionToken(collection);
        token.approve(address(shutdown), 2 ether);
        shutdown.start(collection);

        CollectionShutdown.CollectionShutdownParams memory p = shutdown.collectionParams(collection);
        assertEq(address(p.collectionToken), address(token), "token");
        assertEq(uint256(p.quorumVotes), 1 ether, "half of 2 ether");
        assertEq(uint256(p.shutdownVotes), 2 ether, "full balance voted");
        assertTrue(p.canExecute, "quorum met");
        assertEq(p.availableClaim, 0, "no sale");
        assertEq(p.sweeperPool, address(0), "no sweeper");
        assertEq(token.balanceOf(address(this)), 0, "tokens escrowed");
        assertEq(token.balanceOf(address(shutdown)), 2 ether, "held by shutdown");
        console2.log("fresh quorum");
        console2.log(uint256(p.quorumVotes));
    }
}

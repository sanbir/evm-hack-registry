// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CollectionShutdown.cancel
// returns each recorded vote before it deletes the shutdown record. Everything else
// is the vulnerable file, including CollectionShutdownFixed and the Exploit run.
import "../patch/src/test/41748-h-10-the-users-who-voted-for-collection-shutdown-will-lose-t.sol";

// Patch verification for finding 41748 (CollectionShutdown.cancel drops escrowed votes).
// The control (cancel keeps both votes on the original code) is the PoC's own test,
// test/41748-h-10-the-users-who-voted-for-collection-shutdown-will-lose-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41748PatchTest is Test {
    /// Same run, patched shutdown: cancel returns both votes, so the exploit's check
    /// that the voters stayed at 0 reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("voter1 refunded"));
        e.run();

        assertEq(e.token().totalSupply(), 0, "mints rolled back");
        assertEq(e.token().balanceOf(address(e.voter1())), 0, "voter1");
        assertEq(e.token().balanceOf(address(e.voter2())), 0, "voter2");
        assertEq(e.token().balanceOf(address(e.shutdown())), 0, "nothing locked");
        assertFalse(e.shutdown().cancelled(), "cancel rolled back");
        assertFalse(e.shutdown().canExecute(e.collection()), "not executable");

        // The same steps, without the exploit's require(balance == 0), pay both voters back.
        CollectionToken token = e.token();
        CollectionShutdown shutdown = e.shutdown();
        token.mint(address(e.voter1()), 1 ether);
        token.mint(address(e.voter2()), 1 ether);
        token.mint(address(0x10), 1 ether);
        e.voter1().vote(shutdown, e.collection(), token);
        e.voter2().vote(shutdown, e.collection(), token);
        shutdown.cancel(e.collection());

        assertEq(token.balanceOf(address(e.voter1())), 1 ether, "voter1 refunded");
        assertEq(token.balanceOf(address(e.voter2())), 1 ether, "voter2 refunded");
        assertEq(token.balanceOf(address(0x10)), 1 ether, "non-voter untouched");
        assertEq(token.balanceOf(address(shutdown)), 0, "shutdown empty");
        assertTrue(shutdown.cancelled(), "cancelled");
        assertFalse(shutdown.canExecute(e.collection()), "no longer executable");
        console2.log("patched cancel refunded each voter");
        console2.log(token.balanceOf(address(e.voter1())));
    }

    /// An honest cancel still requires quorum and supply above the cap, then returns
    /// only the escrowed votes. The same voters can vote and be refunded again.
    function test_patched_cancelRefundsEscrowedVotes() public {
        CollectionToken token = new CollectionToken();
        Locker locker = new Locker();
        CollectionShutdown shutdown = new CollectionShutdown(locker);
        shutdown.init(address(token), token);
        Voter a = new Voter();
        Voter b = new Voter();
        token.mint(address(a), 1 ether);
        token.mint(address(b), 1 ether);

        a.vote(shutdown, address(token), token);
        assertEq(token.balanceOf(address(a)), 0, "a escrowed");
        assertEq(token.balanceOf(address(shutdown)), 1 ether, "held");

        vm.expectRevert(bytes("ShutdownNotReachedQuorum"));
        shutdown.cancel(address(token));
        assertEq(token.balanceOf(address(a)), 0, "still escrowed");

        b.vote(shutdown, address(token), token);
        assertTrue(shutdown.canExecute(address(token)), "quorum");
        assertEq(token.balanceOf(address(shutdown)), 2 ether, "both held");

        // Supply is 2 ether, equal to the cap, so cancel must not run and must not pay.
        vm.expectRevert(bytes("InsufficientTotalSupplyToCancel"));
        shutdown.cancel(address(token));
        assertEq(token.balanceOf(address(a)), 0, "a still escrowed");
        assertEq(token.balanceOf(address(b)), 0, "b still escrowed");
        assertEq(token.balanceOf(address(shutdown)), 2 ether, "still held");

        token.mint(address(0x10), 1 ether);
        shutdown.cancel(address(token));

        assertEq(token.balanceOf(address(a)), 1 ether, "a refunded");
        assertEq(token.balanceOf(address(b)), 1 ether, "b refunded");
        assertEq(token.balanceOf(address(0x10)), 1 ether, "third token stays");
        assertEq(token.balanceOf(address(shutdown)), 0, "shutdown empty");
        assertTrue(shutdown.cancelled(), "cancelled");
        assertFalse(shutdown.canExecute(address(token)), "cleared");
        assertEq(token.totalSupply(), 3 ether, "supply unchanged");

        // cancel deletes the token pointer with the shutdown record. Re-init, then the
        // same holders can escrow and be refunded again: their shutdownVoters entries
        // were cleared, so they are recorded on the list a second time.
        shutdown.init(address(token), token);
        a.vote(shutdown, address(token), token);
        b.vote(shutdown, address(token), token);
        assertEq(token.balanceOf(address(shutdown)), 2 ether, "escrowed again");
        shutdown.cancel(address(token));
        assertEq(token.balanceOf(address(a)), 1 ether, "a refunded again");
        assertEq(token.balanceOf(address(b)), 1 ether, "b refunded again");
        assertEq(token.balanceOf(address(shutdown)), 0, "empty again");
        console2.log("second cancel refunded each voter");
        console2.log(token.balanceOf(address(a)));
    }
}

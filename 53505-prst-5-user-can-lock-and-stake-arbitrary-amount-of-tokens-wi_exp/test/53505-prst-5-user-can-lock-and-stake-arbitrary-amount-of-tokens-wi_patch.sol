// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Locker.lockLstAsset
// requires cw_utils::must_pay semantics — only the locked denom, exact amount,
// and a matching coin actually pulled — as Persistence shipped in dexter_core
// commit 94120bc. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/53505-prst-5-user-can-lock-and-stake-arbitrary-amount-of-tokens-wi.sol";

// Patch verification for finding 53505 (PRST-5: lock without paying).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53505-prst-5-user-can-lock-and-stake-arbitrary-amount-of-tokens-wi_exp.sol.
//
// Run offline: cd 53505-prst-5-user-can-lock-and-stake-arbitrary-amount-of-tokens-wi_exp && forge test --offline -vv
contract Finding53505PatchTest is Test {
    /// Same Exploit, patched Locker: Bob's empty-funds lock reverts InvalidAmount,
    /// so joinPool never pays him Alice's 100 LST.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Lst lst = e.lst();
        Locker locker = e.locker();
        Alice alice = e.alice();
        uint256 n = e.N();

        vm.expectRevert(Locker.InvalidAmount.selector);
        e.run();

        assertEq(e.stolen(), 0, "stolen stays 0");
        assertEq(lst.balanceOf(address(e)), 0, "bob got nothing");

        // Replay the same steps so Alice's lock is visible after Bob's call reverts.
        lst.mint(address(alice), n);
        alice.payAndLock(lst, locker, n);
        assertEq(lst.balanceOf(address(locker)), n, "alice paid");
        assertEq(locker.lockAmount(address(alice), keccak256("ux")), n, "alice lock");

        Locker.Coin[] memory none = new Locker.Coin[](0);
        vm.prank(address(e));
        vm.expectRevert(Locker.InvalidAmount.selector);
        locker.lockLstAsset(Locker.Asset("ux", n), none);

        assertEq(locker.lockAmount(address(e), keccak256("ux")), 0, "bob no credit");
        vm.prank(address(e));
        vm.expectRevert(bytes("lock"));
        locker.joinPool("ux", n);

        assertEq(lst.balanceOf(address(e)), 0, "bob still empty");
        assertEq(lst.balanceOf(address(locker)), n, "alice 100 remains");
        assertEq(locker.lockAmount(address(alice), keccak256("ux")), n, "alice credit remains");

        console2.log("locker after blocked lock", lst.balanceOf(address(locker)));
        console2.log("bob LST", lst.balanceOf(address(e)));
        console2.log("alice lock", locker.lockAmount(address(alice), keccak256("ux")));
    }

    /// An honest user still locks a matching coin and later joins the pool.
    function test_patched_lockAndJoinPoolStillWork() public {
        Lst lst = new Lst();
        Locker locker = new Locker(lst, false);
        uint256 n = 100 ether;

        lst.mint(address(this), n);
        lst.approve(address(locker), n);
        Locker.Coin[] memory funds = new Locker.Coin[](1);
        funds[0] = Locker.Coin("ux", n);
        locker.lockLstAsset(Locker.Asset("ux", n), funds);

        assertEq(locker.lockAmount(address(this), keccak256("ux")), n, "credited");
        assertEq(lst.balanceOf(address(locker)), n, "pulled");
        assertEq(lst.balanceOf(address(this)), 0, "user paid");

        locker.joinPool("ux", n);
        assertEq(lst.balanceOf(address(this)), n, "joined");
        assertEq(lst.balanceOf(address(locker)), 0, "locker paid out");
        assertEq(locker.lockAmount(address(this), keccak256("ux")), 0, "credit spent");
    }
}

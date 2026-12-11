// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.redeemYields
// requires msg.sender == user, the mitigation the finding recommends ("enforce
// msg.sender to be equal to user"). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/45456-autonomint-redeem-yields.sol";

// Patch verification for finding 45456 (Autonomint Borrowing::redeemYields debits the
// caller's ABOND but redeems for another `user`).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45456-autonomint-redeem-yields_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45456PatchTest is Test {
    address internal constant VICTIM_USER = address(0xBEEF);

    /// Same attack, patched contract: redeeming for a `user` other than the caller
    /// reverts, so no redemption is booked for 0xBEEF and the caller keeps its bond.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();

        vm.expectRevert(bytes("caller is not user"));
        e.attack();

        // The whole attack was rolled back: nothing debited, nothing credited.
        assertEq(v.bond(address(e)), 0, "seed rolled back with the revert");
        assertEq(v.bond(VICTIM_USER), 0, "no redemption booked for another user");
        assertFalse(e.success(), "attack did not complete");

        // Same state as the attack builds (caller seeded with 100): the cross-user
        // redemption is still refused and both balances stay as they were.
        v.seed(address(e));
        vm.prank(address(e));
        vm.expectRevert(bytes("caller is not user"));
        v.redeemYields(VICTIM_USER, 10);
        assertEq(v.bond(address(e)), 100, "caller's bond untouched");
        assertEq(v.bond(VICTIM_USER), 0, "victim state untouched");
        console2.log("patched: caller bond", v.bond(address(e)), "victim bond", v.bond(VICTIM_USER));
    }

    /// The patched redeemYields still serves its owner: a user redeeming for itself
    /// succeeds, and the debit and the redemption land on the same account, so no
    /// other account's state is touched.
    function test_patched_selfRedeemStillWorks() public {
        Vulnerable v = new Vulnerable();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        v.seed(alice);
        v.seed(bob);

        vm.prank(alice);
        v.redeemYields(alice, 10);
        assertEq(v.bond(alice), 100, "debit and redemption both on alice");
        assertEq(v.bond(bob), 100, "bob untouched");

        vm.prank(bob);
        v.redeemYields(bob, 100);
        assertEq(v.bond(bob), 100, "bob can redeem his full balance for himself");

        // The checked subtraction on the caller still applies: no redeeming more than held.
        address carol = address(0xCA401);
        vm.prank(carol);
        vm.expectRevert(stdError.arithmeticError);
        v.redeemYields(carol, 1);
    }
}

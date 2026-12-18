// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OUSD tracks nonRebasingSupply,
// the total of the opted-out (fixed) balances, and changeSupply refuses a new supply below
// it, as OUSD's changeSupply does by rescaling only newSupply - nonRebasingSupply.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/18214-ousd-total-supply-can-be-arbitrary-even-smaller-than-user-ba.sol";

// Patch verification for finding 18214 (OUSD total supply can fall below an opted-out balance).
// The control (the invariant breaks on the original code) is the PoC's own test,
// test/18214-ousd-total-supply-can-be-arbitrary-even-smaller-than-user-ba_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18214PatchTest is Test {
    /// Same run, patched OUSD: changeSupply(1) is below the 100 fixed tokens of the
    /// opted-out account, so it reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("Supply below non-rebasing balances"));
        e.run();

        // The same three steps on a patched token: the supply cut is refused and the
        // opted-out balance stays covered by the total supply.
        OUSD token = new OUSD();
        token.mint(address(this), 100);
        token.rebaseOptOut();
        assertEq(token.nonRebasingSupply(), 100, "opted-out balance is tracked");
        vm.expectRevert(bytes("Supply below non-rebasing balances"));
        token.changeSupply(1);
        assertEq(token.totalSupply(), 100, "supply unchanged");
        assertEq(token.balanceOf(address(this)), 100, "balance unchanged");
        assertLe(token.balanceOf(address(this)), token.totalSupply(), "balanceOf <= totalSupply");
        emit log_named_uint("opted-out balance", token.balanceOf(address(this)));
        emit log_named_uint("totalSupply after refused cut", token.totalSupply());
    }

    /// The patched token still rebases: the supply can rise freely and fall as far as the
    /// fixed balances, minting to an opted-out account is counted, and an account cannot
    /// be counted twice.
    function test_patched_supplyChangesAboveFixedBalancesStillWork() public {
        OUSD token = new OUSD();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        token.mint(alice, 100);
        token.mint(bob, 50);
        assertEq(token.nonRebasingSupply(), 0, "nobody opted out yet");

        // With no opted-out balances the supply change is accepted as before.
        token.changeSupply(300);
        assertEq(token.totalSupply(), 300, "supply raised");

        vm.prank(alice);
        token.rebaseOptOut();
        assertEq(token.nonRebasingSupply(), 100, "alice's 100 fixed");

        vm.prank(alice);
        vm.expectRevert(bytes("Account has not opted in"));
        token.rebaseOptOut();
        assertEq(token.nonRebasingSupply(), 100, "not counted twice");

        token.mint(alice, 20);
        assertEq(token.nonRebasingSupply(), 120, "mint to an opted-out account is counted");
        assertEq(token.totalSupply(), 320, "mint adds to supply");

        // Down to exactly the fixed balances is allowed; one below is not.
        token.changeSupply(120);
        assertEq(token.totalSupply(), 120, "supply cut to the fixed total");
        assertLe(token.balanceOf(alice), token.totalSupply(), "alice covered");
        vm.expectRevert(bytes("Supply below non-rebasing balances"));
        token.changeSupply(119);
        token.changeSupply(500);
        assertEq(token.totalSupply(), 500, "supply raised again");
    }
}

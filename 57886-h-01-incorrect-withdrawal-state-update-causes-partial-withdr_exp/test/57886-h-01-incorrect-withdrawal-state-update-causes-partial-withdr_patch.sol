// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FundContract._updateUserWithdrawal
// sets isAcquired to (shares != 0) instead of false, the fix Harmonix shipped
// (core-smart-contract fundContract.sol: `isAcquired = shares == 0 ? false : true`).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/57886-h-01-incorrect-withdrawal-state-update-causes-partial-withdr.sol";

// Patch verification for finding 57886 (Shieldify H-01, partial withdrawal clears isAcquired).
// The control (the depositor is left short 600 on the original code) is the PoC's own test,
// test/57886-h-01-incorrect-withdrawal-state-update-causes-partial-withdr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57886PatchTest is Test {
    /// Same run, patched fund: the 400 partial withdrawal keeps isAcquired true, so the
    /// remaining 600 is paid and the run's check that the flag was cleared reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        FundContract fund = e.fund();
        Depositor user = e.user();

        vm.expectRevert(bytes("isAcquired was not cleared"));
        e.run();

        // The same sequence on the same contracts, step by step: 400, then the remaining 600.
        token.mint(address(fund), 1000 ether);
        fund.seed(address(user), 1000 ether, 1000 ether);

        uint256 first = user.pull(fund, 400 ether);
        (uint256 amountLeft, uint256 sharesLeft, bool acquired) = fund.withdrawals(address(user));
        assertEq(first, 400 ether, "first partial pays 400");
        assertEq(sharesLeft, 600 ether, "600 shares remain");
        assertEq(amountLeft, 600 ether, "600 assets remain");
        assertTrue(acquired, "flag stays set while shares remain");

        uint256 second = user.pull(fund, 600 ether);
        assertEq(second, 600 ether, "the remaining 600 is paid");
        assertEq(token.balanceOf(address(user)), 1000 ether, "depositor holds the full 1000");
        assertEq(token.balanceOf(address(fund)), 0, "nothing stranded in the fund");

        (amountLeft, sharesLeft, acquired) = fund.withdrawals(address(user));
        assertEq(sharesLeft, 0, "position closed");
        assertEq(amountLeft, 0, "no assets owed");
        assertFalse(acquired, "flag cleared once shares hit zero");
        console2.log("patched: first paid", first / 1 ether);
        console2.log("patched: second paid", second / 1 ether);
    }

    /// The patched fund still closes positions correctly: a full withdrawal clears the flag,
    /// a closed position cannot be withdrawn again, and three partials pay the exact total.
    function test_patched_withdrawalsCloseAndPayExactly() public {
        MockToken token = new MockToken();
        FundContract fund = new FundContract(address(token));
        Depositor alice = new Depositor();
        Depositor bob = new Depositor();
        token.mint(address(fund), 1500 ether);

        // Full withdrawal in one call: paid in full, flag cleared, a further call reverts.
        fund.seed(address(alice), 1000 ether, 1000 ether);
        assertEq(alice.pull(fund, 1000 ether), 1000 ether, "full withdrawal paid");
        (,, bool aliceAcquired) = fund.withdrawals(address(alice));
        assertFalse(aliceAcquired, "flag cleared after a full withdrawal");
        vm.expectRevert(bytes("not acquired"));
        alice.pull(fund, 1 ether);

        // Three partials of a 300-share / 500-asset position: pro-rata, exact total.
        fund.seed(address(bob), 300 ether, 500 ether);
        uint256 p1 = bob.pull(fund, 100 ether);
        uint256 p2 = bob.pull(fund, 100 ether);
        (,, bool bobAcquired) = fund.withdrawals(address(bob));
        assertTrue(bobAcquired, "flag kept after two partials");
        uint256 p3 = bob.pull(fund, 100 ether);
        assertEq(p1 + p2 + p3, 500 ether, "partials sum to the acquired amount");
        (uint256 amt, uint256 sh, bool done) = fund.withdrawals(address(bob));
        assertEq(sh, 0, "bob closed");
        assertEq(amt, 0, "bob owed nothing");
        assertFalse(done, "bob flag cleared");
        vm.expectRevert(bytes("not acquired"));
        bob.pull(fund, 1 ether);

        assertEq(token.balanceOf(address(alice)), 1000 ether, "alice paid");
        assertEq(token.balanceOf(address(bob)), 500 ether, "bob paid");
        assertEq(token.balanceOf(address(fund)), 0, "fund paid out exactly");
    }
}

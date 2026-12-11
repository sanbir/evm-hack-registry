// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AToken._afterTokenTransfer
// reads the prior supply and balances in shares (scaledSupply / scaledBalance, the
// synthetic's super.totalSupply / super.balanceOf), as Cod3x did in commit 92f8ffaf.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// run it performs.
import "../patch/src/test/49180-mix-of-scaled-and-non-scaled-parameters-in-aftertokentransf.sol";

// Patch verification for finding 49180 (scaled and unscaled amounts mixed in
// _afterTokenTransfer). The control (Bob is paid 400 on the original code) is the
// PoC's own test, test/49180-mix-of-scaled-and-non-scaled-parameters-in-aftertokentransf_exp.sol.
//
// Run offline: forge test --offline -vv
contract ScaledMixPatchTest is Test {
    address internal constant BOB = 0x0000000000000000000000000000000000000B0b;
    address internal constant ALICE = address(0xA11CE);
    uint256 internal constant SHARES = 1000 ether;
    uint256 internal constant MOVE = 400 ether;

    /// Same run, patched AToken: Bob's prior balance is reported as 0 shares, so the
    /// exploit's check that it got the mixed 400 fails and Bob is paid nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken reward = e.reward();
        AToken atoken = e.atoken();

        vm.expectRevert(bytes("recipient prior balance was not the mixed 400"));
        e.run();

        // The run was rolled back: no INC minted to Bob or anyone else.
        assertEq(reward.balanceOf(BOB), 0, "bob paid nothing");
        assertEq(reward.totalSupply(), 0, "no INC minted");

        // The same transfer on the patched AToken (1000 shares, index 2, 400 shares to an
        // empty Bob) now reports share balances on both sides.
        atoken.dealShares(address(this), SHARES);
        atoken.transfer(BOB, 1, MOVE);
        assertEq(atoken.reportedTo(), 0, "bob prior shares");
        assertEq(atoken.reportedFrom(), SHARES, "sender prior shares");
        assertEq(reward.balanceOf(BOB), 0, "bob still unpaid");
        assertEq(reward.balanceOf(address(this)), SHARES, "sender paid on its 1000 prior shares");
        console2.log("patched reportedTo / reportedFrom");
        console2.log(atoken.reportedTo());
        console2.log(atoken.reportedFrom());
    }

    /// The patched AToken still pays honest holders on their real prior share balance,
    /// matches the one-scale control on the same sequence, and its views still report
    /// underlying (shares times the index).
    function test_patched_transfersReportPriorShareBalances() public {
        Exploit e = new Exploit();
        RewardToken reward = e.reward();
        AToken atoken = e.atoken();
        FixedAToken control = e.fixedToken();

        atoken.dealShares(ALICE, SHARES);
        atoken.dealShares(BOB, 100 ether);
        control.dealShares(ALICE, SHARES);
        control.dealShares(BOB, 100 ether);

        // Alice -> Bob, Bob already holds 100 shares.
        vm.prank(ALICE);
        atoken.transfer(BOB, 1, MOVE);
        assertEq(atoken.reportedFrom(), SHARES, "alice prior 1000 shares");
        assertEq(atoken.reportedTo(), 100 ether, "bob prior 100 shares");
        assertEq(reward.balanceOf(BOB), 100 ether, "bob paid on 100 shares");

        vm.prank(ALICE);
        control.transfer(BOB, 1, MOVE);
        assertEq(control.reportedFrom(), atoken.reportedFrom(), "same as control (from)");
        assertEq(control.reportedTo(), atoken.reportedTo(), "same as control (to)");

        // Bob -> Alice: prior balances are the post-first-transfer shares.
        vm.prank(BOB);
        atoken.transfer(ALICE, 1, 50 ether);
        assertEq(atoken.reportedFrom(), 500 ether, "bob prior 500 shares");
        assertEq(atoken.reportedTo(), 600 ether, "alice prior 600 shares");

        // Views still report underlying = shares * INDEX.
        assertEq(atoken.balanceOf(ALICE, 1), 650 ether * 2, "alice underlying");
        assertEq(atoken.balanceOf(BOB, 1), 450 ether * 2, "bob underlying");
        assertEq(atoken.totalSupply(1), 1100 ether * 2, "supply underlying");
    }
}

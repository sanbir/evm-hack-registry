// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): claimCollateral
// withdraws the recorded surplus with staker.onWithdrawal, as the deployed
// TroveManager does. Everything else is the vulnerable file, including Exploit.
import "../patch/src/test/55114-h-04-borrowers-fail-to-claim-their-surplus-collateral-pashov.sol";

// Patch verification for finding 55114 (claimCollateral transfers from the trove manager).
// The control (the claim reverts and 6 stays on the original code) is the PoC's own test,
// test/55114-h-04-borrowers-fail-to-claim-their-surplus-collateral-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55114PatchTest is Test {
    /// Same run, patched trove manager: the claim pays the 6 from the staker, so the
    /// exploit's check that the claim reverted fails and the payment is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Collateral token = e.token();
        Staker staker = e.staker();
        TroveManager tm = e.tm();
        Borrower borrower = e.borrower();

        assertEq(token.balanceOf(address(staker)), 0, "staker starts empty");
        assertEq(token.balanceOf(address(this)), 0, "caller starts unpaid");
        assertEq(tm.surplusBalances(address(borrower)), 0, "no surplus yet");

        vm.expectRevert(bytes("claim should revert"));
        e.run();

        assertEq(token.balanceOf(address(staker)), 0, "staker still empty");
        assertEq(token.balanceOf(address(this)), 0, "caller unpaid");
        assertEq(token.balanceOf(address(tm)), 0, "trove manager still empty");
        assertEq(tm.surplusBalances(address(borrower)), 0, "surplus rolled back");
        assertEq(e.stuck(), 0, "stuck flag rolled back");
        assertEq(e.paid(), 0, "paid flag rolled back");
        assertFalse(e.claimed(), "claimed flag rolled back");
        console2.log("patched run reverted");
        console2.log("staker balance", token.balanceOf(address(staker)));
        console2.log("caller balance", token.balanceOf(address(this)));
    }

    /// An honest borrower is paid the recorded surplus from the staker. A second claim
    /// reverts, an uncredited caller moves nothing, and stake above the surplus stays.
    function test_patched_claimPaysRecordedSurplusFromStaker() public {
        (Collateral token, Staker staker, TroveManager tm, Borrower borrower) = _fresh();
        token.mint(address(staker), 6 ether);
        tm.addCollateralSurplus(address(borrower), 6 ether);

        vm.prank(address(borrower));
        tm.claimCollateral(address(this));
        assertEq(token.balanceOf(address(this)), 6 ether, "receiver got the recorded 6");
        assertEq(token.balanceOf(address(staker)), 0, "staker paid out");
        assertEq(token.balanceOf(address(tm)), 0, "trove manager never holds the tokens");
        assertEq(tm.surplusBalances(address(borrower)), 0, "surplus cleared");

        vm.prank(address(borrower));
        vm.expectRevert(bytes("No collateral available to claim"));
        tm.claimCollateral(address(this));
        assertEq(token.balanceOf(address(this)), 6 ether, "second claim pays nothing");
        assertEq(token.balanceOf(address(staker)), 0, "staker stays empty");

        (Collateral token2, Staker staker2, TroveManager tm2, Borrower borrower2) = _fresh();
        token2.mint(address(staker2), 10 ether);
        tm2.addCollateralSurplus(address(borrower2), 6 ether);
        vm.prank(address(borrower2));
        tm2.claimCollateral(address(this));
        assertEq(token2.balanceOf(address(this)), 6 ether, "only the recorded 6");
        assertEq(token2.balanceOf(address(staker2)), 4 ether, "other stake stays");
        assertEq(token2.balanceOf(address(tm2)), 0, "trove manager still empty");
        assertEq(tm2.surplusBalances(address(borrower2)), 0, "surplus cleared");

        tm2.addCollateralSurplus(address(borrower2), 4 ether);
        borrower2.claimFixed(tm2, address(this));
        assertEq(token2.balanceOf(address(this)), 10 ether, "claimFixed paid the remaining 4");
        assertEq(token2.balanceOf(address(staker2)), 0, "staker empty");
        assertEq(tm2.surplusBalances(address(borrower2)), 0, "surplus cleared");

        (Collateral token3, Staker staker3, TroveManager tm3, Borrower borrower3) = _fresh();
        token3.mint(address(staker3), 6 ether);
        tm3.addCollateralSurplus(address(borrower3), 6 ether);
        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("No collateral available to claim"));
        tm3.claimCollateral(address(0xB0B));
        assertEq(token3.balanceOf(address(staker3)), 6 ether, "uncredited claim moves nothing");
        assertEq(token3.balanceOf(address(0xB0B)), 0, "uncredited caller unpaid");
        assertEq(tm3.surplusBalances(address(borrower3)), 6 ether, "borrower surplus unchanged");

        console2.log("honest claim paid", uint256(6 ether));
        console2.log("other stake kept", uint256(4 ether));
    }

    function _fresh()
        internal
        returns (Collateral token, Staker staker, TroveManager tm, Borrower borrower)
    {
        token = new Collateral();
        staker = new Staker(token);
        tm = new TroveManager(token, staker);
        borrower = new Borrower();
    }
}

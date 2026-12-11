// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Lending.MAX_REPAY_GRACE_FEE
// is 400 (4% with PRECISION = 10000 = 100%) instead of 4 * PRECISION, the fix Altr
// shipped in commit 34a671e. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the repayment it performs.
import "../patch/src/test/60243-inconsistent-use-of-basis-points-leading-to-enormous-fees-qu.sol";

// Patch verification for finding 60243 (Altr Lending: grace fee cap stored as 4 * PRECISION).
// The control (the 4,000 fee on a 1,000 debt on the original code) is the PoC's own test,
// test/60243-inconsistent-use-of-basis-points-leading-to-enormous-fees-qu_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding60243PatchTest is Test {
    address internal constant FEE_TO = 0x3333333333333333333333333333333333333333;
    address internal constant LENDER = 0x5555555555555555555555555555555555555555;

    /// Same run, patched Lending: the grace fee on the 1,000 debt is 40, so the exploit's
    /// check that 4,000 reached the fee recipient fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("fee"));
        e.run();

        // Rolled back: nothing was deployed or paid inside run().
        assertEq(address(e.token()), address(0), "no token left behind");
        assertEq(address(e.lending()), address(0), "no lending left behind");
        assertEq(e.charged(), 0, "no fee recorded");

        // The same repayment outside the exploit's assertion: 40 fee, not 4,000.
        Asset token = new Asset();
        Lending lending = new Lending(token, FEE_TO, LENDER);
        assertEq(lending.repayGraceFee(), 400, "grace fee is 400 bps");
        token.mint(address(this), 1_000 ether + 4_000 ether);
        token.approve(address(lending), type(uint256).max);
        lending.repay(1_000 ether);
        assertEq(token.balanceOf(FEE_TO), 40 ether, "fee recipient gets 4% = 40");
        assertEq(lending.feeCharged(), 40 ether, "stored fee 40");
        assertEq(token.balanceOf(LENDER), 1_000 ether, "lender gets the principal");
        assertEq(token.balanceOf(address(this)), 3_960 ether, "borrower keeps the 3,960 excess");
        console2.log("patched grace fee on 1,000 debt");
        console2.log(lending.feeCharged());
    }

    /// The patched Lending still charges the grace fee as a percentage: 4% of any debt,
    /// never more than the debt, and the cap is below PRECISION (100%).
    function test_patched_graceFeeIsFourPercent() public {
        Asset token = new Asset();
        Lending lending = new Lending(token, FEE_TO, LENDER);
        assertEq(lending.MAX_REPAY_GRACE_FEE(), 400, "cap 400 bps");
        assertLt(lending.MAX_REPAY_GRACE_FEE(), lending.PRECISION(), "cap below 100%");

        token.mint(address(this), 10_000 ether);
        token.approve(address(lending), type(uint256).max);

        lending.repay(2_500 ether);
        assertEq(lending.feeCharged(), 100 ether, "4% of 2,500 is 100");
        assertEq(token.balanceOf(LENDER), 2_500 ether, "principal 2,500");

        lending.repay(50 ether);
        assertEq(lending.feeCharged(), 2 ether, "4% of 50 is 2");

        assertEq(token.balanceOf(FEE_TO), 102 ether, "fees 100 + 2");
        assertEq(token.balanceOf(LENDER), 2_550 ether, "principal 2,500 + 50");
        assertEq(token.balanceOf(address(this)), 10_000 ether - 2_652 ether, "borrower paid 2,652");
    }
}

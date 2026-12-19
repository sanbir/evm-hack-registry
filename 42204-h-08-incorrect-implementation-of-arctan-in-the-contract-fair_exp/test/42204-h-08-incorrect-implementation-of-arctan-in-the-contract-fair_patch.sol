// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FairSideFormula._arctan
// uses abs(a) in (a - ONE) and in APPROX_B * a, as Code4rena H-08 recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the run it performs.
import "../patch/src/test/42204-h-08-incorrect-implementation-of-arctan-in-the-contract-fair.sol";

// Patch verification for finding 42204 (FairSideFormula._arctan omits abs(a)).
// The control (the overpay happens on the original code) is the PoC's own test,
// test/42204-h-08-incorrect-implementation-of-arctan-in-the-contract-fair_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding42204PatchTest is Test {
    uint256 internal constant FAIR_PAY = 462161581698724154;
    uint256 internal constant BUGGY_PAY = 551361581698724154;

    /// Same run, patched curve: buy mints the fair amount, so the exploit's check
    /// for the buggy payout reverts and the mint is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("paid"));
        e.run();

        assertEq(e.fsd().balanceOf(address(e)), 0, "mint rolled back");
        assertEq(e.fsd().totalSupply(), 0, "no FSD left minted");

        // Same curve, honest buy: the fair amount is paid and nothing more.
        uint256 paid = e.curve().buy(1 ether);
        assertEq(paid, FAIR_PAY, "fair payout");
        assertEq(e.fsd().balanceOf(address(this)), FAIR_PAY, "minted fair amount");
        assertEq(e.curve().calculateDeltaOfFSD(1 ether), e.curve().fairDelta(1 ether), "delta matches fair");
        console.log("patched buy FSD", paid);
        console.log("buggy payout was", BUGGY_PAY);
    }

    /// The patched curve still serves a buyer: negative-a capital pays the report
    /// value, and a positive-a capital still matches the fair helper.
    function test_patched_buyPaysFairOnNegativeAndPositiveA() public {
        Fsd fsd = new Fsd();
        FairSideFormula curve = new FairSideFormula(fsd);

        uint256 paidNeg = curve.buy(1 ether);
        assertEq(paidNeg, FAIR_PAY, "negative a pays the report value");
        assertEq(fsd.balanceOf(address(this)), FAIR_PAY, "minted");
        assertEq(curve.calculateDeltaOfFSD(1 ether), curve.fairDelta(1 ether), "negative a matches fair");

        int256 posDelta = curve.calculateDeltaOfFSD(int256(0.5 ether));
        assertEq(posDelta, curve.fairDelta(int256(0.5 ether)), "positive a unchanged");
        uint256 paidPos = curve.buy(0.5 ether);
        uint256 expectPos = uint256(posDelta < 0 ? -posDelta : posDelta);
        assertEq(paidPos, expectPos, "positive a buy pays the same delta");
        assertEq(fsd.totalSupply(), FAIR_PAY + paidPos, "both buys minted");
    }
}

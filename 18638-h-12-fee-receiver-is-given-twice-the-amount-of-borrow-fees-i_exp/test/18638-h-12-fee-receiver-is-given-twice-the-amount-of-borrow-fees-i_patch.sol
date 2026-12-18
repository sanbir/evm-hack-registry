// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pricing.settle sums
// totalNetCostAmount as the gross fees (positionFeeAmount + fundingFeeAmount +
// borrowingFeeAmount - traderDiscountAmount), the form gmx-synthetics shipped in
// commit 221d207, so the fee receiver's borrowing-fee slice is counted once.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/18638-h-12-fee-receiver-is-given-twice-the-amount-of-borrow-fees-i.sol";

// Patch verification for finding 18638 (GMX H-12: fee receiver paid the borrowing-fee slice twice).
// The control (the double payment happens on the original code) is the PoC's own test,
// test/18638-h-12-fee-receiver-is-given-twice-the-amount-of-borrow-fees-i_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18638PatchTest is Test {
    uint256 internal constant FACTOR_SLOT = 4; // PricingBase.borrowingFeeReceiverFactorStored

    /// Same run, patched pricing: the close charges 1,000 and pays the receiver 300, so the
    /// exploit's check that the receiver got 600 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Pricing pricing = e.pricing();
        Usd token = e.token();
        address receiver = address(e.receiver());
        address pool = address(e.pool());

        vm.expectRevert(bytes("paid"));
        e.run();

        // Nothing was paid out: the receiver never got the 600.
        assertEq(token.balanceOf(receiver), 0, "receiver paid nothing");
        assertEq(token.balanceOf(pool), 0, "pool paid nothing");
        assertEq(pricing.paidToReceiver(), 0, "no payout recorded");

        // The same settlement the exploit performs, on the patched code, pays the slice once.
        pricing.seed(address(this), receiver, pool);
        pricing.settle();
        assertEq(pricing.totalNetCostAmount(), 1_000e18, "charged 1000, not 1300");
        assertEq(pricing.totalNetCostAmount(), pricing.fairNetCostAmount(), "charge is the fair cost");
        assertEq(pricing.paidToReceiver(), 300e18, "receiver paid 300 once");
        assertEq(token.balanceOf(receiver), 300e18, "receiver balance 300");
        assertEq(token.balanceOf(pool), 700e18, "pool still gets 700");
        assertEq(token.balanceOf(address(pricing)), 300e18, "trader keeps 300 of the 1300 deposit");
        console2.log("patched charge / receiver payout");
        console2.log(pricing.totalNetCostAmount());
        console2.log(pricing.paidToReceiver());
    }

    /// The patched settlement still splits the borrowing fee correctly for any receiver factor:
    /// receiver + pool always equals the 1,000 borrowing fee, which is exactly the charge.
    function test_patched_borrowingFeeSplitAcrossFactors() public {
        _checkSplit(3 * 10 ** 29, 300e18); // 30%: the PoC's factor
        _checkSplit(5 * 10 ** 29, 500e18); // 50%
        _checkSplit(0, 0); // 0%: everything to the pool
        _checkSplit(10 ** 30, 1_000e18); // 100%: everything to the receiver
    }

    function _checkSplit(uint256 factor, uint256 expectedReceiver) internal {
        Usd token = new Usd();
        Pricing pricing = new Pricing(token);
        address receiver = makeAddr("receiver");
        address pool = makeAddr("pool");
        pricing.seed(address(this), receiver, pool);
        vm.store(address(pricing), bytes32(FACTOR_SLOT), bytes32(factor));
        assertEq(pricing.borrowingFeeReceiverFactorStored(), factor, "factor set");

        pricing.settle();

        uint256 fee = pricing.BORROWING_FEE();
        assertEq(pricing.totalNetCostAmount(), fee, "charge is the borrowing fee once");
        assertEq(pricing.totalNetCostAmount(), pricing.fairNetCostAmount(), "matches fair cost");
        assertEq(token.balanceOf(receiver), expectedReceiver, "receiver slice");
        assertEq(token.balanceOf(pool), fee - expectedReceiver, "pool slice");
        assertEq(token.balanceOf(address(pricing)), 1_300e18 - fee, "trader keeps the rest");
    }
}

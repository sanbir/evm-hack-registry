// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FundingRateOracle.getFundingRate
// returns 0 for a negative funding rate instead of casting it to uint256. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/49435-underflow-of-rate-value-leads-to-incorrect-interest-rate-cal.sol";

// Patch verification for finding 49435 (Liquorice FundingRateOracle casts a negative int256 to uint256).
// The control (the borrower is charged the whole principal on the original code) is the PoC's own test,
// test/49435-underflow-of-rate-value-leads-to-incorrect-interest-rate-cal_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49435PatchTest is Test {
    address internal constant ASSET = address(0xA55E7);

    /// Same run, patched oracle: the -1000 rate reads as 0, no interest is charged, and the
    /// exploit's check that it got the underflowed rate fails, so the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20Mini token = e.token();
        LendingPool pool = e.pool();
        address borrower = address(e.borrower());

        vm.expectRevert(bytes("cast was not an underflow"));
        e.run();

        // The run was rolled back: the borrower keeps the 1000 principal, the pool holds nothing.
        assertEq(token.balanceOf(borrower), 1000 ether, "borrower keeps principal");
        assertEq(token.balanceOf(address(pool)), 0, "pool charged nothing");

        // The same state the exploit sets up (-1000 stored) now prices at 0 and charges 0,
        // even when the pool call goes through.
        e.consumer().setRate(e.TICKER(), -1000);
        uint256 rate = e.oracle().getFundingRate(ASSET);
        assertEq(rate, 0, "negative rate floored at 0");
        uint256 interest = pool.charge(borrower, 1000 ether);
        assertEq(interest, 0, "no interest on a negative rate");
        assertEq(token.balanceOf(borrower), 1000 ether, "borrower still holds 1000");
        assertEq(token.balanceOf(address(pool)), 0, "pool still holds 0");
        console2.log("patched rate for -1000:", rate);
        console2.log("patched interest on 1000e18:", interest);
    }

    /// Non-negative rates pass through unchanged, and the pool still charges and clamps them
    /// exactly as before. Every negative value, int256.min included, reads as 0.
    function test_patched_positiveRatesStillCharged() public {
        ERC20Mini token = new ERC20Mini();
        FundingRateConsumer consumer = new FundingRateConsumer();
        FundingRateOracle oracle = new FundingRateOracle(consumer);
        LendingPool pool = new LendingPool(token, oracle, ASSET);
        Borrower borrower = new Borrower();
        oracle.addAsset(ASSET, "TEST");
        token.mint(address(borrower), 1000 ether);
        borrower.approve(token, address(pool), type(uint256).max);

        // 5% rate: returned as is, 50 interest on 1000 principal.
        consumer.setRate("TEST", 5e16);
        assertEq(oracle.getFundingRate(ASSET), 5e16, "positive rate unchanged");
        assertEq(pool.charge(address(borrower), 1000 ether), 50 ether, "5% interest");
        assertEq(token.balanceOf(address(pool)), 50 ether, "pool got 50");

        // Zero rate: zero interest.
        consumer.setRate("TEST", 0);
        assertEq(oracle.getFundingRate(ASSET), 0, "zero rate");
        assertEq(pool.charge(address(borrower), 100 ether), 0, "no interest at 0");

        // A real rate above the cap is still clamped to 100% by the pool.
        consumer.setRate("TEST", 2e18);
        assertEq(oracle.getFundingRate(ASSET), 2e18, "large positive rate unchanged");
        assertEq(pool.charge(address(borrower), 100 ether), 100 ether, "clamped to 100%");
        assertEq(token.balanceOf(address(borrower)), 850 ether, "borrower paid 50 + 0 + 100");

        // Negative values, including the extreme ones, never become huge unsigned rates.
        consumer.setRate("TEST", -1);
        assertEq(oracle.getFundingRate(ASSET), 0, "-1 floored");
        consumer.setRate("TEST", type(int256).min);
        assertEq(oracle.getFundingRate(ASSET), 0, "int256.min floored");
        consumer.setRate("TEST", type(int256).max);
        assertEq(oracle.getFundingRate(ASSET), uint256(type(int256).max), "int256.max unchanged");
    }
}

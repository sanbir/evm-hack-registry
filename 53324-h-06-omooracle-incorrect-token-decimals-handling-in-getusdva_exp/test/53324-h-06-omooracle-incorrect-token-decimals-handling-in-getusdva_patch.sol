// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoOracle.getUSDValue
// divides by 10**token.decimals() as well as the feed decimals, the scaling
// Pashov H-06 recommended. Everything else is byte-for-byte the vulnerable
// file, including OmoOracleFixed, the Exploit and the attack it runs.
import "../patch/src/test/53324-h-06-omooracle-incorrect-token-decimals-handling-in-getusdva.sol";

// Patch verification for finding 53324 (getUSDValue ignores token decimals).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53324-h-06-omooracle-incorrect-token-decimals-handling-in-getusdva_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53324PatchTest is Test {
    /// Same attack, patched oracle: 1_000_000 USDC is valued at 1e24, so
    /// borrow reverts and the attacker receives no USDC.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken usdc = e.usdc();
        MockToken dai = e.dai();
        Lender lender = e.lender();
        OmoOracle oracle = e.oracle();

        assertEq(oracle.getUSDValue(address(usdc), 1_000_000e6), 1e24, "patched USDC value");
        assertEq(oracle.getUSDValue(address(dai), 1e18), 1e18, "patched DAI value");

        vm.expectRevert(bytes("undercollateralized"));
        e.run();

        assertEq(usdc.balanceOf(address(e)), 0, "attacker got no USDC");
        assertEq(dai.balanceOf(address(lender)), 0, "run rolled back: lender holds no DAI");
        assertEq(usdc.balanceOf(address(lender)), 0, "run rolled back: lender holds no USDC");
        assertEq(lender.debtOf(address(e)), 0, "no debt booked");
        assertEq(lender.collateralOf(address(e)), 0, "no collateral booked");
    }

    /// The patched oracle still prices both tokens, and the lender still
    /// lets 1 DAI borrow 1 USDC while rejecting 1_000_000 USDC.
    function test_patched_oraclePricesAndHonestBorrowStillWork() public {
        PriceFeed feed = new PriceFeed();
        MockToken dai = new MockToken("Dai", "DAI", 18);
        MockToken usdc = new MockToken("USD Coin", "USDC", 6);
        OmoOracle oracle = new OmoOracle(feed);
        Lender lender = new Lender(oracle, dai, usdc);
        feed.setAnswer(address(dai), 1e8);
        feed.setAnswer(address(usdc), 1e8);

        assertEq(oracle.getUSDValue(address(dai), 1e18), 1e18, "1 DAI is 1e18 USD");
        assertEq(oracle.getUSDValue(address(usdc), 1e6), 1e18, "1 USDC is 1e18 USD");
        assertEq(oracle.getUSDValue(address(usdc), 1_000_000e6), 1e24, "1_000_000 USDC is 1e24 USD");

        dai.mint(address(this), 1e18);
        dai.approve(address(lender), 1e18);
        lender.deposit(1e18);
        usdc.mint(address(lender), 1_000_000e6);

        vm.expectRevert(bytes("undercollateralized"));
        lender.borrow(1_000_000e6);
        assertEq(usdc.balanceOf(address(this)), 0, "over-borrow paid nothing");
        assertEq(usdc.balanceOf(address(lender)), 1_000_000e6, "lender kept the USDC");

        uint256 out = lender.borrow(1e6);
        assertEq(out, 1e6, "1 USDC borrow");
        assertEq(usdc.balanceOf(address(this)), 1e6, "received 1 USDC");
        assertEq(usdc.balanceOf(address(lender)), 1_000_000e6 - 1e6, "lender paid 1 USDC");
        assertEq(lender.debtOf(address(this)), 1e6, "debt booked as 1 USDC");
        assertEq(dai.balanceOf(address(lender)), 1e18, "lender still holds the 1 DAI");
    }
}

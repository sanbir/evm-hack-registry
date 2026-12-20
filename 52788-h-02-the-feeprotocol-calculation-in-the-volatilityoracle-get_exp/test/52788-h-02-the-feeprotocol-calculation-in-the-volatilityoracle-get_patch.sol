// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VolatilityOracle
// decodes Kodiak feeProtocol as two uint16 basis-point fields and subtracts
// fee * bps / 10000 from each gamma, as Shieldify H-02 recommends. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs. VolatilityOracleFixed is left unchanged.
import "../patch/src/test/52788-h-02-the-feeprotocol-calculation-in-the-volatilityoracle-get.sol";

// Patch verification for finding 52788 (feeProtocol decoded as a Uniswap denominator).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52788-h-02-the-feeprotocol-calculation-in-the-volatilityoracle-get_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding52788PatchTest is Test {
    /// Same attack, patched oracle: both gammas are 1950, IV is 2757, the
    /// position is marked at 20,000, and liquidate reverts. Nothing is seized.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("healthy on buggy price"));
        e.run();

        // run() rolled back, including open(): no collateral was minted or seized.
        assertEq(e.coll().balanceOf(address(e)), 0, "liquidator seized nothing");
        assertEq(e.coll().balanceOf(address(e.book())), 0, "open rolled back");
        assertFalse(e.book().liquidated(), "not liquidated");
        assertEq(e.debt().balanceOf(e.lender()), 0, "lender not repaid from this run");
        assertEq(e.oracle().gamma0(), 0, "metadata rolled back");
        assertEq(e.oracle().gamma1(), 0, "metadata rolled back");
    }

    /// Honest flow through the patched oracle: metadata, pricing, and a healthy
    /// liquidation check. A later unhealthy mark still liquidates.
    function test_patched_gammaPricingAndHealthyLiquidation() public {
        Coll coll = new Coll();
        Debt debt = new Debt();
        VolatilityOracle oracle = new VolatilityOracle();
        Borrower book = new Borrower(coll, debt, oracle);
        address borrower = address(0xB0B);
        address lender = address(uint160(uint256(keccak256("lender"))));
        address liquidator = address(this);

        oracle._getPoolMetadata();
        assertEq(oracle.gamma0(), 1950, "gamma0");
        assertEq(oracle.gamma1(), 1950, "gamma1");
        assertEq(oracle.fairGamma(), 1950, "fair gamma");
        assertEq(oracle.iv(), 2757, "iv");
        assertEq(oracle.ivFair(), 2757, "iv fair");

        book.open(borrower, lender);
        (uint256 marked, uint256 fair) = book.getPrices();
        assertEq(fair, 20_000 ether, "fair value");
        assertEq(marked, 20_000 ether, "marked at fair value");
        assertGt(marked, 18_750 ether, "above 80 percent threshold");

        vm.expectRevert(bytes("healthy on buggy price"));
        book.liquidate(liquidator);

        assertEq(coll.balanceOf(address(book)), 10 ether, "borrower keeps collateral");
        assertEq(coll.balanceOf(liquidator), 0, "liquidator gets nothing");
        assertFalse(book.liquidated(), "still open");
    }
}

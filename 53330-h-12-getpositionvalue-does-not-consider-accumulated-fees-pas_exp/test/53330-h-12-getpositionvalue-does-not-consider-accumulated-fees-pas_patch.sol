// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoOracle.getPositionValue
// binds tokensOwed0 and tokensOwed1 from positions() and converts those fees with the
// liquidity amounts, as Pashov H-12 recommended. Everything else is byte-for-byte the
// vulnerable file, including OmoOracleFixed, the Exploit and the attack it runs.
import "../patch/src/test/53330-h-12-getpositionvalue-does-not-consider-accumulated-fees-pas.sol";

// Patch verification for finding 53330 (getPositionValue ignores accumulated fees).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53330-h-12-getpositionvalue-does-not-consider-accumulated-fees-pas_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53330PatchTest is Test {
    /// Same attack, patched oracle: the position is valued at 1250, so the 1100 debt
    /// is covered, liquidate seizes nothing, and run() reverts on the short-report check.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OmoOracle oracle = e.oracle();
        Market market = e.market();
        FeeToken fees = e.fees();
        PositionManager pm = e.pm();

        uint256 reported = oracle.getPositionValue(address(pm), 1, address(fees));
        assertEq(reported, 1250, "fees included");
        console2.log("patched getPositionValue", reported);

        vm.expectRevert(bytes("reported value"));
        e.run();

        // The run was rolled back: the market is not liquidated and still holds the 250.
        assertFalse(market.liquidated(), "not liquidated");
        assertEq(fees.balanceOf(address(market)), 250, "market kept the fees");
        assertEq(fees.balanceOf(address(this)), 0, "liquidator received nothing");
        assertEq(e.seized(), 0, "nothing seized");
        assertEq(e.reported(), 0, "run rolled back");
    }

    /// The patched oracle still values a position, a covered debt is not liquidated,
    /// and a position whose value is still below the debt can be liquidated.
    function test_patched_valuationAndLiquidationStillWork() public {
        FeeToken fees = new FeeToken();
        PositionManager pm = new PositionManager(address(fees), address(fees));
        OmoOracle oracle = new OmoOracle();
        Market market = new Market(address(oracle), address(pm), address(fees), address(fees));
        fees.mint(address(market), 250);

        (uint256 amount0, uint256 amount1) = oracle.getLiquidityAmounts(address(pm), 1, 1000);
        assertEq(amount0, 1000, "amount0");
        assertEq(amount1, 0, "amount1");
        assertEq(oracle.convertTokenValue(address(fees), 250, address(fees)), 250, "convert");

        uint256 covered = oracle.getPositionValue(address(pm), 1, address(fees));
        assertEq(covered, 1250, "1000 liquidity + 250 fees");
        uint256 seizedCovered = market.liquidate();
        assertEq(seizedCovered, 0, "covered debt seizes nothing");
        assertFalse(market.liquidated(), "healthy position stays open");
        assertEq(fees.balanceOf(address(market)), 250, "market still holds the fees");
        assertEq(fees.balanceOf(address(this)), 0, "caller received nothing");

        // Drop the owed fees so liquidity alone (1000) is below the 1100 debt.
        // slot 2 packs liquidity (low 128) with owed0 (high 128); keep liquidity.
        vm.store(address(pm), bytes32(uint256(2)), bytes32(uint256(1000)));
        uint256 short = oracle.getPositionValue(address(pm), 1, address(fees));
        assertEq(short, 1000, "no fees left");
        uint256 seizedShort = market.liquidate();
        assertEq(seizedShort, 250, "underwater position still liquidates");
        assertTrue(market.liquidated(), "marked liquidated");
        assertEq(fees.balanceOf(address(this)), 250, "liquidator paid");
        assertEq(fees.balanceOf(address(market)), 0, "market paid the 250");
    }
}

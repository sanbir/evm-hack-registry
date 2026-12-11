// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CompoundV2Connector._convertSharesToAssets
// divides shares * exchangeRate by 1e18 instead of 10 ** (10 + decimals), as Balmy's fix
// (earn-periphery PR 101) does. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/46430-compoundv2connector-convertsharestoassets-magnitude-scalar-c.sol";

// Patch verification for finding 46430 (CompoundV2Connector magnitude scalar).
// The control (the 1 DAI liquidation succeeds on the original code) is the PoC's own test,
// test/46430-compoundv2connector-convertsharestoassets-magnitude-scalar-c_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46430PatchTest is Test {
    /// Same attack, patched connector: the position is priced at its true 2e26, 1 DAI of debt
    /// is not above that, so liquidate() reverts with "solvent" and no collateral moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Dai dai = e.dai();
        CompoundV2Connector connector = e.connector();

        assertEq(dai.balanceOf(address(e)), 1 ether, "attacker starts with 1 DAI");
        assertEq(dai.balanceOf(address(connector)), 2e26, "collateral backing the position");

        vm.expectRevert(bytes("solvent"));
        e.run();

        // Nothing moved: the attacker keeps only its 1 DAI, the connector keeps the 2e26.
        assertEq(dai.balanceOf(address(e)), 1 ether, "no DAI seized");
        assertEq(dai.balanceOf(address(connector)), 2e26, "collateral intact");
        assertEq(connector.cBalance(), 1e16, "position not closed");
        assertEq(connector.debt(), 1 ether, "debt not repaid");

        uint256 price = connector._convertSharesToAssets(1e16);
        assertEq(price, 2e26, "priced at the true redeem value");
        console2.log("patched price of 1e16 cTokens at 2e28");
        console2.log(price);
    }

    /// The patched conversion is the redeem value for any underlying, and a position whose
    /// debt really exceeds its collateral can still be liquidated.
    function test_patched_pricingAndRealLiquidationWork() public {
        // 18 decimals (DAI): 1e16 cTokens at 2e28 are worth 2e26, the DAI the connector pays out.
        Dai dai = new Dai();
        CompoundV2Connector c18 = new CompoundV2Connector(dai, 18);
        c18.load(1e16, 2e28, 3e26);
        assertEq(c18._convertSharesToAssets(1e16), 2e26, "18 decimals: true value");

        // 6 decimals (USDC-like, exchange rate 2.2e14): the old formula divided by
        // 10 ** (10 + max(6, 8)) = 1e18 here, so the result is unchanged for <= 8 decimals.
        CompoundV2Connector c6 = new CompoundV2Connector(dai, 6);
        c6.load(1e8, 2.2e14, 0);
        assertEq(c6._convertSharesToAssets(1e8), 22_000, "6 decimals: 0.022 units per cToken");

        // A genuinely underwater position (debt 3e26 > collateral 2e26) is still liquidatable:
        // the liquidator repays 3e26 and receives the 2e26 redeem value.
        dai.mint(address(c18), 2e26);
        dai.mint(address(this), 3e26);
        dai.approve(address(c18), type(uint256).max);
        uint256 seized = c18.liquidate(address(this));
        assertEq(seized, 2e26, "seized the true collateral");
        assertEq(c18.priced(), 2e26, "priced before liquidation");
        assertEq(dai.balanceOf(address(this)), 2e26, "liquidator paid 3e26, got 2e26");
        assertEq(dai.balanceOf(address(c18)), 3e26, "connector holds the repaid debt");
        assertEq(c18.debt(), 0, "debt cleared");
        assertEq(c18.cBalance(), 0, "position closed");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BondingCurve._handleMigrationFailed
// writes the ETH amount into reserve0 and the token amount into reserve1, as the deployed
// g8keepBondingCurve does. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/45307-h-02-incorrect-reserve-assignment-leads-to-reserve-mismatch.sol";

// Patch verification for finding 45307 (g8keep: failed migration stores the reserves backwards).
// The control (the buyer gets dust on the original code) is the PoC's own test,
// test/45307-h-02-incorrect-reserve-assignment-leads-to-reserve-mismatch_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45307PatchTest is Test {
    /// Same run, patched curve: the failed migration records 5 WETH / 500 G8 in the right
    /// slots, the 1 WETH buy is quoted fairly, so the exploit's check that the buyer was
    /// robbed fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BondingCurve curve = e.curve();
        Erc20 ethToken = e.ethToken();
        Erc20 bond = e.bond();

        vm.expectRevert(bytes("buyer was not robbed"));
        e.run();

        // Nothing happened: the curve did not take the buyer's WETH for dust.
        assertEq(ethToken.balanceOf(address(curve)), 5 ether, "curve WETH unchanged");
        assertEq(ethToken.balanceOf(address(e)), 1 ether, "buyer keeps its 1 WETH");
        assertEq(bond.balanceOf(address(e)), 0, "no dust bought");
        assertEq(e.tokenOut(), 0, "no buy recorded");

        // The same failed-migration state is now recorded the right way round.
        curve.handleMigrationFailed(5 ether, uint112(500 ether));
        assertEq(curve.reserve0(), 5 ether, "reserve0 = ETH");
        assertEq(curve.reserve1(), 500 ether, "reserve1 = tokens");
    }

    /// After a failed migration the patched curve prices a buy like the true reserves:
    /// 1 WETH against 5 WETH / 500 G8 returns the fair ~83 G8, and the buyer receives it.
    function test_patched_failedMigrationBuyIsFair() public {
        Erc20 ethToken = new Erc20("WETH");
        Erc20 bond = new Erc20("G8");
        BondingCurve curve = new BondingCurve(ethToken, bond);
        ethToken.mint(address(curve), 5 ether);
        bond.mint(address(curve), 500 ether);
        ethToken.mint(address(this), 1 ether);

        curve.handleMigrationFailed(5 ether, uint112(500 ether));
        assertEq(curve.curveStatus() & 1, 1, "failed-migration flag set");
        assertEq(curve.reserve0(), 5 ether, "ETH reserve");
        assertEq(curve.reserve1(), 500 ether, "token reserve");

        ethToken.approve(address(curve), 1 ether);
        uint256 out = curve.buy(1 ether);
        uint256 fair = curve.getAmountOut(1 ether, 5 ether, 500 ether);
        assertEq(out, fair, "quote uses the true orientation");
        assertGt(out, 80 ether, "about 83 G8");
        assertEq(bond.balanceOf(address(this)), out, "buyer receives the tokens");
        assertEq(ethToken.balanceOf(address(curve)), 6 ether, "curve receives the 1 WETH");
        console2.log("patched buy output (G8 wei)");
        console2.log(out);
    }
}

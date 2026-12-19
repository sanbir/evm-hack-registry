// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeEngine.charge multiplies
// collateral, MAX_FEE, interest and the year, then divides once. The whole-percent
// utilization and the integer rate are gone. FeeEngineFixed and Exploit are unchanged.
import "../patch/src/test/41278-h-1-fee-precision-loss-disrupts-liquidations-and-causes-loss.sol";

// Patch verification for finding 41278 (FeeEngine.charge truncates the borrow fee).
// The control (the short fee on the original code) is the PoC's own test,
// test/41278-h-1-fee-precision-loss-disrupts-liquidations-and-causes-loss_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41278PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched engine: charge pays the fair fee, so the exploit's check that
    /// it got the short 9467.28e18 fails and the unpaid-fee marker is never left behind.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        FeeEngine engine = e.engine();
        Marker marker = e.marker();
        address lp = e.lp();

        assertEq(token.balanceOf(address(engine)), e.COLLATERAL(), "seeded");
        assertEq(token.balanceOf(lp), 0, "lp starts empty");

        vm.expectRevert(bytes("buggy"));
        e.run();

        // The run was rolled back: no shortfall marked, the engine still holds the collateral.
        assertEq(marker.balanceOf(SINK), 0, "nothing unpaid");
        assertEq(token.balanceOf(lp), 0, "lp transfer undone");
        assertEq(token.balanceOf(address(engine)), e.COLLATERAL(), "collateral stays");
        assertEq(engine.paid(), 0, "paid rolled back");
        assertEq(engine.util(), 0, "no truncated utilization");
        assertEq(engine.rate(), 0, "no truncated rate");
        console2.log("patched run reverted; sink UNPAID");
        console2.log(marker.balanceOf(SINK));
    }

    /// An honest charge on the patched engine pays the same fair fee as FeeEngineFixed.
    /// LPs receive 11281.83174378e18. The engine keeps the rest of the 100_000e18.
    function test_patched_chargePaysTheFairFee() public {
        Token token = new Token();
        FeeEngine engine = new FeeEngine(address(token));
        address lp = address(new LpSink());
        engine.setLp(lp);
        token.mint(address(engine), 100_000 ether);

        uint256 paid = engine.charge();
        assertEq(paid, 11281831743780000000000, "fair");
        assertEq(engine.paid(), paid, "stored");
        assertEq(token.balanceOf(lp), paid, "lp");
        assertEq(token.balanceOf(address(engine)), 100_000 ether - paid, "left");
        assertEq(paid - 9467280000000000000000, 1814551743780000000000, "gap vs buggy");
        assertEq(engine.util(), 0, "util not truncated");
        assertEq(engine.rate(), 0, "rate not truncated");

        Token token2 = new Token();
        FeeEngineFixed fixedEngine = new FeeEngineFixed(address(token2), address(this));
        token2.mint(address(fixedEngine), 100_000 ether);
        uint256 control = fixedEngine.charge();
        assertEq(control, paid, "matches FeeEngineFixed");
        assertEq(token2.balanceOf(address(this)), control, "control receiver");
        console2.log("patched fee");
        console2.log(paid);
        console2.log("engine left");
        console2.log(token.balanceOf(address(engine)));
    }
}

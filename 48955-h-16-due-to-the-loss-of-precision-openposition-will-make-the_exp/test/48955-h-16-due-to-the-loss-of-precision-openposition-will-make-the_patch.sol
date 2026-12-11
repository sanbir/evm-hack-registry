// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Position._borrowLimit rounds
// the desired position size UP instead of flooring it, the first mitigation the Code4rena
// finding recommends. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the.sol";

// Patch verification for finding 48955 (Rubicon H-16, precision loss in openPosition).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the_exp.sol.
//
// Run offline: cd 48955-h-16-due-to-the-loss-of-precision-openposition-will-make-the_exp && forge test --offline -vv
contract PrecisionLossLeveragePatchTest is Test {
    uint256 constant WAD = 1e18;

    /// Same attack, patched Position: leverage 1e18+1 on a 4e8 margin no longer turns into a
    /// full collateral-factor borrow. The PoC's own check that lastBorrow is 0 fails, and the
    /// position ends with no debt at ~1x.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Position position = exploit.position();
        BathToken bath = exploit.bath();
        MockERC20 asset = exploit.asset();

        vm.expectRevert(bytes("lastBorrow should be 0"));
        exploit.run();

        // The revert rolls everything back: nothing borrowed, the pool keeps its 10e18.
        assertEq(position.borrowedAmount(), 0, "nothing borrowed");
        assertEq(bath.debt(address(position)), 0, "no debt booked");
        assertEq(asset.balanceOf(address(bath)), 10e18, "pool cash intact");

        // The same openPosition call outside the PoC's assertions: the position gets the
        // leverage it asked for (~1x), not 1.7x.
        vm.startPrank(address(exploit));
        asset.approve(address(position), exploit.INIT());
        position.openPosition(exploit.INIT(), exploit.LEVERAGE());
        vm.stopPrank();

        emit log_named_uint("lastBorrow", position.lastBorrow());
        emit log_named_uint("borrowedAmount", position.borrowedAmount());
        emit log_named_uint("actualLeverage", position.actualLeverage());
        assertGt(position.lastBorrow(), 0, "partial last borrow, not 100%");
        assertEq(position.borrowedAmount(), 0, "no extra borrow for ~1x");
        assertEq(bath.debt(address(position)), 0, "no debt");
        assertEq(position.actualLeverage(), 1e18, "leverage stays 1x, not 1.7x");
        assertLe(position.actualLeverage(), exploit.LEVERAGE(), "does not overshoot request");
    }

    /// An ordinary leveraged open still works: 1.5x on a 1e18 margin borrows ~0.5e18 and
    /// ends at ~1.5x (one wei of rounding below), the same as the original code.
    function test_patched_leveragedOpenStillWorks() public {
        MockERC20 asset = new MockERC20("WBTC", "WBTC");
        BathToken bath = new BathToken(asset);
        Position position = new Position(bath, asset);
        asset.mint(address(bath), 10e18);
        asset.mint(address(this), 1e18);

        asset.approve(address(position), 1e18);
        position.openPosition(1e18, 15e17);

        emit log_named_uint("lastBorrow", position.lastBorrow());
        emit log_named_uint("borrowedAmount", position.borrowedAmount());
        emit log_named_uint("actualLeverage", position.actualLeverage());
        assertEq(position.lastLimit(), 1, "one loop");
        assertApproxEqAbs(position.borrowedAmount(), 5e17, 1, "borrows ~0.5e18");
        assertEq(bath.debt(address(position)), position.borrowedAmount(), "debt booked");
        assertApproxEqAbs(position.actualLeverage(), 15e17, 1, "leverage ~1.5x");
        assertLe(position.actualLeverage(), 15e17, "never above the request");
        assertEq(bath.collat(address(position)), 1e18, "margin supplied");
    }
}

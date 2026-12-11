// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Position.openPosition sizes
// the new borrow from this open's own margin (initMargin * CF) instead of
// bath.maxBorrow(address(this)), which also counts the unused room left by earlier
// positions, as the Code4rena H-13 recommendation asks. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/48952-h-13-when-opening-a-position-the-collateral-of-the-previous.sol";

// Patch verification for finding 48952 (Rubicon H-13: opening a position borrows
// against the previous position's collateral).
// The control (the second open drives the account to the liquidation threshold on
// the original code) is the PoC's own test,
// test/48952-h-13-when-opening-a-position-the-collateral-of-the-previous_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48952PatchTest is Test {
    /// Same run, patched Position: the 1.8x open borrows only its own 0.7e18 of room,
    /// the first position's 0.1e18 buffer is left alone, so the run's check that the
    /// account reached the liquidation threshold fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Position position = e.position();
        BathToken bath = e.bath();
        MockERC20 asset = e.asset();

        vm.expectRevert(bytes("at liquidation threshold"));
        e.run();

        // Rolled back: the Position has no collateral and no debt, the user keeps 2e18.
        assertEq(bath.debt(address(position)), 0, "no debt booked");
        assertEq(bath.balanceOf(address(position)), 0, "no collateral");
        assertEq(asset.balanceOf(address(e)), 2e18, "user funds back");

        // The same two opens, replayed by this test against the exploit's Position.
        asset.mint(address(this), 2e18);
        asset.approve(address(position), type(uint256).max);
        position.openPosition(1e18, 16e17);
        assertEq(bath.debt(address(position)), 6e17, "first open borrows 0.6e18");
        assertEq(bath.liquidity(address(position)), 1e17, "first buffer 0.1e18");

        position.openPosition(1e18, 18e17);
        uint256 liq = bath.liquidity(address(position));
        console2.log("patched liquidity after second open");
        console2.log(liq);
        console2.log("patched debt after second open");
        console2.log(bath.debt(address(position)));
        assertEq(bath.debt(address(position)), 13e17, "second open borrows only its own 0.7e18");
        assertEq(liq, 1e17, "first position's 0.1e18 buffer is kept: not at the threshold");
        assertGt(liq, 0, "account is not at the liquidation threshold");
    }

    /// The patched Position still opens leveraged positions: a single open borrows
    /// the same as before, and a second open on an account that already holds a
    /// position borrows exactly what it would on a fresh account.
    function test_patched_openPositionBorrowsOwnRoomOnly() public {
        MockERC20 asset = new MockERC20("WBTC", "WBTC");
        BathToken bath = new BathToken(asset);
        asset.mint(address(this), 20e18);
        asset.approve(address(bath), type(uint256).max);
        bath.supply(10e18); // lender cash

        // Fresh account, 1e18 @ 1.6x: borrows 0.6e18, under its 0.7e18 room (unchanged).
        Position p1 = new Position(bath, asset);
        asset.approve(address(p1), type(uint256).max);
        uint256 before = asset.balanceOf(address(bath));
        p1.openPosition(1e18, 16e17);
        assertEq(bath.debt(address(p1)), 6e17, "single open: 0.6e18 borrowed");
        assertEq(bath.balanceOf(address(p1)), 1e18, "single open: 1e18 collateral");
        assertEq(bath.liquidity(address(p1)), 1e17, "single open: 0.1e18 buffer");
        assertEq(asset.balanceOf(address(p1)), 6e17, "borrowed asset delivered");
        assertEq(asset.balanceOf(address(bath)), before + 1e18 - 6e17, "market cash");

        // Fresh account, 1e18 @ 1.8x: borrows 0.7e18 (its own room).
        Position p2 = new Position(bath, asset);
        asset.approve(address(p2), type(uint256).max);
        p2.openPosition(1e18, 18e17);
        uint256 freshBorrow = bath.debt(address(p2));
        assertEq(freshBorrow, 7e17, "fresh 1.8x open borrows 0.7e18");

        // Same 1.8x open on p1, which already holds the 1.6x position: identical borrow.
        uint256 debtBefore = bath.debt(address(p1));
        p1.openPosition(1e18, 18e17);
        assertEq(bath.debt(address(p1)) - debtBefore, freshBorrow, "second open borrows like a fresh one");
        assertEq(bath.liquidity(address(p1)), 1e17, "earlier position's buffer untouched");

        // A low-leverage open still borrows only what it asks for.
        Position p3 = new Position(bath, asset);
        asset.approve(address(p3), type(uint256).max);
        p3.openPosition(1e18, 12e17);
        assertEq(bath.debt(address(p3)), 2e17, "1.2x open borrows 0.2e18");
    }
}

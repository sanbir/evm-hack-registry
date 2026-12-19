// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Market._isSolvent
// converts the collateral share with yieldBox.toAmount before applying
// (EXCHANGE_RATE_PRECISION / FEE_PRECISION) * collateralizationRate, as the
// Code4rena H-45 recommendation asks. Everything else is the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso.sol";

// Patch verification for finding 27535 (Market._isSolvent scales the share
// before yieldBox.toAmount). The control (dust share borrows on the original
// code) is the PoC's own test,
// test/27535-h-45-sglliquidation-computeassetamounttosolvency-market-isso_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding27535PatchTest is Test {
    /// Same run, patched market: toAmount(1e8 - 1) is 0, so borrow(100) reverts
    /// and no debt is left behind.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Market market = exp.market();

        assertEq(market.userCollateralShare(address(exp)), 1e8 - 1, "dust share posted");
        assertEq(market.correctCollateralAmount(address(exp)), 0, "real amount is 0");
        assertEq(market.userBorrowPart(address(exp)), 0, "no debt yet");

        vm.expectRevert(bytes("insolvant"));
        exp.run();

        assertEq(market.userBorrowPart(address(exp)), 0, "debt rolled back");
        assertEq(market.totalBorrowElastic(), 0, "total debt rolled back");
        assertEq(exp.borrowed(), 0, "exploit recorded no borrow");
        assertEq(market.correctCollateralAmount(address(exp)), 0, "still zero real collateral");
        assertEq(market.userCollateralShare(address(exp)), 1e8 - 1, "share unchanged");
        // Zero debt is still solvent (the early return). Any positive borrow against this share fails.
        assertTrue(market.isSolvent(address(exp)));
        vm.expectRevert(bytes("insolvant"));
        market.borrow(address(exp), 1);
        assertEq(market.userBorrowPart(address(exp)), 0, "even 1 unit is rejected");

        console2.log("patched borrow part");
        console2.log(market.userBorrowPart(address(exp)));
        console2.log("patched real collateral amount");
        console2.log(market.correctCollateralAmount(address(exp)));
    }

    /// One amount unit (1e8 shares) still supports 750 of debt. A share that
    /// toAmount rounds away does not raise that cap, and one unit past it reverts.
    function test_patched_honestCollateralStillBorrows() public {
        MockYieldBox yb = new MockYieldBox();
        Market market = new Market(yb);
        address user = address(0xB0B);

        // No debt is solvent (the zero-borrow early return is unchanged).
        assertTrue(market.isSolvent(user));
        assertEq(market.userBorrowPart(user), 0);

        market.addCollateral(user, 1e8);
        assertEq(market.correctCollateralAmount(user), 1, "1e8 share is 1 amount");

        // amount * (1e18/1e5) * 75000 / 1e15 = 750.
        market.borrow(user, 750);
        assertEq(market.userBorrowPart(user), 750, "borrows the full 75%");
        assertEq(market.totalBorrowElastic(), 750);
        assertTrue(market.isSolvent(user));

        vm.expectRevert(bytes("insolvant"));
        market.borrow(user, 1);
        assertEq(market.userBorrowPart(user), 750, "one past the cap rolls back");

        // A second full unit raises the cap by another 750.
        market.addCollateral(user, 1e8);
        assertEq(market.correctCollateralAmount(user), 2);
        market.borrow(user, 750);
        assertEq(market.userBorrowPart(user), 1500);
        assertTrue(market.isSolvent(user));

        // One extra share still converts to 0 additional amount, so the cap stays 1500.
        market.addCollateral(user, 1);
        assertEq(market.userCollateralShare(user), 2e8 + 1);
        assertEq(market.correctCollateralAmount(user), 2, "fractional share rounds away");
        vm.expectRevert(bytes("insolvant"));
        market.borrow(user, 1);
        assertEq(market.userBorrowPart(user), 1500, "fraction did not raise the cap");

        console2.log("honest collateral amount");
        console2.log(market.correctCollateralAmount(user));
        console2.log("honest borrow part");
        console2.log(market.userBorrowPart(user));
    }
}

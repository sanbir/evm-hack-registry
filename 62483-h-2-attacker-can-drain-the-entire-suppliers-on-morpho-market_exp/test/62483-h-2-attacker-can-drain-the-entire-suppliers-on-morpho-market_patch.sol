// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): YieldStrategy.price() returns 0
// unless a lending-router call has set the current account, the fix Notional shipped in
// notional-v4 PR #10 ("disable borrowing directly from Morpho"). Everything else is the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62483-h-2-attacker-can-drain-the-entire-suppliers-on-morpho-market.sol";

// Patch verification for finding 62483 (Notional Exponent H-2).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62483-h-2-attacker-can-drain-the-entire-suppliers-on-morpho-market_exp.sol.
//
// Run offline: forge test --offline -vv
contract MorphoDrainPatchTest is Test {
    uint256 constant SUPPLIER_USDC = 500_000e6;

    MockERC20 yieldTok;
    MockERC20 usdc;
    YieldStrategy y;
    MockMorpho morpho;

    /// Same attack, patched strategy: Morpho-facing price() is 0 outside a router call, so the
    /// donation cannot inflate it and run() reverts at its own "price did not inflate" check.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 loan = e.usdc();
        MockMorpho m = e.morpho();

        vm.expectRevert(bytes("price did not inflate"));
        e.run();

        assertEq(loan.balanceOf(address(m)), SUPPLIER_USDC, "suppliers keep 500k USDC");
        assertEq(loan.balanceOf(address(e)), 0, "attacker got no USDC");
        assertEq(m.totalBorrowAssets(), 0, "nothing borrowed");
        emit log_named_uint("Morpho USDC after patched run", loan.balanceOf(address(m)));
    }

    /// The same steps without the exploit's own sanity checks: the direct Morpho.borrow
    /// reverts with LTV (price 0), and the router refuses an account with a pending withdrawal.
    function test_patched_directBorrowAndRouterBorrowRefused() public {
        _deployMarket();
        uint256 shares = _enter(address(this), 1000e18);

        y.initiateWithdraw(shares);
        yieldTok.mint(address(this), 1e18);
        yieldTok.transfer(address(y), 1e18); // donation

        assertEq(y.price(), 0, "Morpho-facing price is 0 outside the router");

        vm.expectRevert(bytes("LTV"));
        morpho.borrow(SUPPLIER_USDC, address(this), address(this));

        LendingRouter router = y.lendingRouter();
        vm.expectRevert(bytes("CannotEnterPosition"));
        router.borrow(morpho, SUPPLIER_USDC);

        vm.expectRevert(bytes("Unauthorized"));
        y.setCurrentAccount(address(this));

        assertEq(usdc.balanceOf(address(morpho)), SUPPLIER_USDC, "suppliers keep 500k USDC");
        assertEq(morpho.totalBorrowAssets(), 0, "nothing borrowed");
    }

    /// Honest borrower: through the lending router the strategy prices collateral at the
    /// fair rate (1000 shares -> max 1000 USDC), borrowing works up to that limit, and the
    /// deposit / withdraw cycle is unchanged.
    function test_patched_routerBorrowAtFairPrice() public {
        _deployMarket();
        address alice = makeAddr("alice");
        uint256 shares = _enter(alice, 1000e18);
        LendingRouter router = y.lendingRouter();

        vm.startPrank(alice);
        router.borrow(morpho, 600e6);
        assertEq(usdc.balanceOf(alice), 600e6, "borrowed 600 USDC");
        assertEq(morpho.borrowAssets(alice), 600e6, "debt booked");

        router.borrow(morpho, 400e6); // exactly the fair limit: 1000e18 shares * 1e24 / 1e36
        assertEq(usdc.balanceOf(alice), 1000e6, "borrowed up to 1000 USDC");

        vm.expectRevert(bytes("LTV"));
        router.borrow(morpho, 1);

        assertEq(y.price(), 0, "window closed again after the router call");

        y.initiateWithdraw(shares);
        uint256 out = y.finalizeWithdraw();
        vm.stopPrank();
        assertEq(out, 1000e18, "withdrawal returns the deposit");
        assertEq(yieldTok.balanceOf(alice), 1000e18, "alice has her yield tokens back");
    }

    function _deployMarket() internal {
        yieldTok = new MockERC20("Gauge LP", "gLP", 18);
        usdc = new MockERC20("USD Coin", "USDC", 6);
        y = new YieldStrategy(yieldTok, usdc);
        morpho = new MockMorpho(usdc, y);
        usdc.mint(address(this), SUPPLIER_USDC);
        usdc.approve(address(morpho), SUPPLIER_USDC);
        morpho.supply(SUPPLIER_USDC);
    }

    function _enter(address who, uint256 amount) internal returns (uint256 shares) {
        yieldTok.mint(who, amount);
        vm.startPrank(who);
        yieldTok.approve(address(y), amount);
        shares = y.deposit(amount);
        morpho.supplyCollateral(who, shares);
        vm.stopPrank();
    }
}

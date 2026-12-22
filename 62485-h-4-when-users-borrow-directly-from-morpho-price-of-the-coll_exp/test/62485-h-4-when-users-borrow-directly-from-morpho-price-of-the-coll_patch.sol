// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../patch/src/test/62485-h-4-when-users-borrow-directly-from-morpho-price-of-the-coll.sol";

/// Patched model: YieldStrategy.price() returns 0 without an account context (Notional's fix),
/// and in the lending-router context it prices through the request-aware path.
/// The control (attack succeeds on the original code) is the PoC's own test_exploit().
contract MorphoMispricePatchTest is Test {
    Exploit e;
    YieldStrategy y;
    MockMorpho morpho;
    MockERC20 usdc;
    MockERC20 yt;

    function setUp() public {
        e = new Exploit();
        y = e.y();
        morpho = e.morpho();
        usdc = e.usdc();
        yt = e.yieldTok();
    }

    /// Same attack, same Exploit contract: the direct Morpho price read is 0, so the exploit's
    /// own overpricing check fails and nothing is borrowed.
    function test_patched_exploitBlocked() public {
        uint256 liqBefore = morpho.liquidity();
        assertEq(liqBefore, 200e18);

        vm.expectRevert(bytes("Morpho overprices vs request"));
        e.run();

        // Harm did not happen: no loan tokens left Morpho, no debt, attacker holds no USDC.
        assertEq(morpho.liquidity(), liqBefore, "Morpho liquidity unchanged");
        assertEq(usdc.balanceOf(address(morpho)), liqBefore, "Morpho USDC unchanged");
        assertEq(morpho.debt(address(e)), 0, "no debt booked");
        assertEq(usdc.balanceOf(address(e)), 0, "attacker borrowed nothing");

        // And a direct borrow attempt against collateral prices at 0 -> LTV.
        assertEq(y.price(), 0, "no account context -> price 0");
        console.log("direct Morpho price() on patched code:", y.price());
    }

    /// Honest user through the lending-router context (no withdraw request): priced at the
    /// global rate and can borrow up to that LTV, exactly as before.
    function test_patched_routerBorrowStillWorks() public {
        yt.mint(address(this), 100e18);
        yt.approve(address(y), 100e18);
        uint256 shares = y.deposit(100e18);
        morpho.supplyCollateral(address(this), shares);

        y.setCurrentAccount(address(this));
        uint256 p = y.price();
        assertEq(p, y.convertToAssets(1e18) * 1e18, "router context, no request -> global rate");
        uint256 maxB = (shares * p) / 1e36;
        morpho.borrow(maxB, address(this), address(this));
        y.clearCurrentAccount();

        assertEq(usdc.balanceOf(address(this)), maxB, "borrowed full LTV");
        assertEq(morpho.debt(address(this)), maxB);
        console.log("router borrow (no request):", maxB);
    }

    /// Account with a withdraw request, through the router context: priced at the request value,
    /// so borrowing above request-backed LTV reverts while borrowing up to it works.
    function test_patched_routerPricesWithdrawRequest() public {
        yt.mint(address(this), 100e18);
        yt.approve(address(y), 100e18);
        uint256 shares = y.deposit(100e18);
        morpho.supplyCollateral(address(this), shares);

        y.setCurrentAccount(address(this));
        y.initiateWithdraw(shares);
        uint256 p = y.price();
        assertEq(p, y.priceFor(address(this)), "router context -> request-aware price");
        uint256 maxCorrect = (shares * p) / 1e36;

        vm.expectRevert(bytes("LTV"));
        morpho.borrow(maxCorrect + 1, address(this), address(this));

        morpho.borrow(maxCorrect, address(this), address(this));
        y.clearCurrentAccount();

        assertEq(usdc.balanceOf(address(this)), maxCorrect, "borrow capped at request value");
        console.log("router borrow cap with request:", maxCorrect);
    }
}

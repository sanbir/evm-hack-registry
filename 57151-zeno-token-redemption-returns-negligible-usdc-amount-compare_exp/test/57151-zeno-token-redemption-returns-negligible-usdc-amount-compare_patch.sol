// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Zeno.redeem scales the bond
// count to USDC base units (usdcAmount = amount * 10**6), checks the reserve against
// usdcAmount and transfers usdcAmount, as the CodeHawks recommendation asks. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57151-zeno-token-redemption-returns-negligible-usdc-amount-compare.sol";

// Patch verification for finding 57151 (ZENO.redeem pays raw bond units of USDC).
// The control (the dust payout happens on the original code) is the PoC's own test,
// test/57151-zeno-token-redemption-returns-negligible-usdc-amount-compare_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57151PatchTest is Test {
    address internal constant BUSINESS = address(0xBEEF);
    uint256 internal constant PRICE = 99_998_959;

    /// Same run, patched Zeno: redeem(100) pays 100 USDC, so the exploit's check that it
    /// got the 100-base-unit dust payout fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usdc usdc = e.usdc();
        Zeno zeno = e.zeno();

        vm.expectRevert(bytes("dust"));
        e.run();

        // Rolled back: nothing bought, no reserve stranded, the holder kept its 10,000 USDC.
        assertEq(usdc.balanceOf(address(e)), 10_000 * 10 ** 6, "holder keeps its USDC");
        assertEq(usdc.balanceOf(address(zeno)), 0, "no reserve left behind");
        assertEq(zeno.balanceOf(address(e)), 0, "no bonds");
        assertEq(e.returned(), 0, "no dust recorded");

        // The same sequence on fresh patched contracts: buy 100, fund the 100 USDC face
        // reserve, redeem 100. The holder is paid the full face value and the reserve empties.
        (Usdc u, Zeno z, Auction a) = _deploy();
        u.mint(address(this), 10_000 * 10 ** 6);
        u.approve(address(a), type(uint256).max);
        a.buy(100);
        assertEq(u.balanceOf(BUSINESS), 100 * PRICE, "9,999.8959 USDC paid");
        u.mint(address(z), 100 * 10 ** 6);

        uint256 beforeBal = u.balanceOf(address(this));
        z.redeem(100);
        uint256 paid = u.balanceOf(address(this)) - beforeBal;
        assertEq(paid, 100 * 10 ** 6, "100 USDC, not 100 base units");
        assertEq(u.balanceOf(address(z)), 0, "face reserve paid out, nothing retained");
        assertEq(z.balanceOf(address(this)), 0, "bonds burned");
        assertEq(u.balanceOf(address(this)), 100_104_100, "holder ends with 0.1041 change + 100 USDC");
        console2.log("patched redeem(100) pays (USDC base units)");
        console2.log(paid);
    }

    /// Honest holders still redeem through the patched function: partial redemptions pay
    /// 1 USDC per bond, an under-funded reserve is caught before any transfer, and the
    /// maturity gate still applies.
    function test_patched_redeemPaysFaceValuePerBond() public {
        (Usdc u, Zeno z, Auction a) = _deploy();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        u.mint(alice, 10_000 * 10 ** 6);
        u.mint(bob, 10_000 * 10 ** 6);
        vm.prank(alice);
        u.approve(address(a), type(uint256).max);
        vm.prank(bob);
        u.approve(address(a), type(uint256).max);
        vm.prank(alice);
        a.buy(60);
        vm.prank(bob);
        a.buy(40);

        // Reserve funded for only 50 bonds: alice can take 30, but a 30 + 30 run-on cannot.
        u.mint(address(z), 50 * 10 ** 6);
        uint256 aliceBefore = u.balanceOf(alice);
        vm.prank(alice);
        z.redeem(30);
        assertEq(u.balanceOf(alice) - aliceBefore, 30 * 10 ** 6, "30 bonds pay 30 USDC");
        assertEq(u.balanceOf(address(z)), 20 * 10 ** 6, "20 USDC reserve left");

        // 30 more bonds need 30 USDC but only 20 remain: the scaled check reverts
        // (the vulnerable check compared the reserve with 30 and let it through).
        vm.prank(alice);
        vm.expectRevert(Zeno.InsufficientBalance.selector);
        z.redeem(30);
        assertEq(z.balanceOf(alice), 30, "bonds not burned on revert");

        // Top up to cover every outstanding bond; both holders redeem the rest at 1 USDC each.
        u.mint(address(z), 50 * 10 ** 6);
        vm.prank(alice);
        z.redeem(30);
        uint256 bobBefore = u.balanceOf(bob);
        vm.prank(bob);
        z.redeem(40);
        assertEq(u.balanceOf(bob) - bobBefore, 40 * 10 ** 6, "40 bonds pay 40 USDC");
        assertEq(u.balanceOf(alice) - aliceBefore, 60 * 10 ** 6, "60 bonds pay 60 USDC");
        assertEq(u.balanceOf(address(z)), 0, "reserve exactly covers 100 bonds");
        assertEq(z.totalSupply(), 0, "all bonds burned");

        // Maturity gate unchanged.
        Zeno late = new Zeno(u, block.timestamp + 1 days);
        vm.expectRevert(Zeno.BondNotRedeemable.selector);
        late.redeem(1);
    }

    function _deploy() internal returns (Usdc u, Zeno z, Auction a) {
        u = new Usdc();
        z = new Zeno(u, 1);
        a = new Auction(u, z, BUSINESS);
        z.setMinter(address(a));
    }
}

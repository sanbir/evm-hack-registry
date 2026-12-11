// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PublicSale._computeTokens
// multiplies the 6-decimal result by 10^(saleToken.decimals() - 6), as the Pashov
// recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/49882-h-01-sale-token-amount-is-not-adjusted-per-its-decimals-pash.sol";

// Patch verification for finding 49882 (DefiApp PublicSale._computeTokens ignores the
// sale token's decimals). The control (the buyer gets 1e11 instead of 1e23 on the
// original code) is the PoC's own test,
// test/49882-h-01-sale-token-amount-is-not-adjusted-per-its-decimals-pash_exp.sol.
//
// Run offline: forge test --offline -vv
contract DefiAppSaleDecimalsPatchTest is Test {
    /// Same run, patched sale: depositUSDC pays the fair 1e23 HOME, so the exploit's
    /// check that the buyer got the 1e11 dust fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken usdc = e.usdc();
        MockToken home = e.home();
        PublicSale sale = e.sale();

        vm.expectRevert(bytes("dust"));
        e.run();

        // Rolled back: no USDC taken, the sale still holds its whole inventory.
        assertEq(home.balanceOf(address(e)), 0, "no HOME moved");
        assertEq(usdc.balanceOf(address(sale)), 0, "no USDC taken");
        assertEq(home.balanceOf(address(sale)), 100000 ether, "inventory intact");

        // The same purchase (1000 USDC at 0.01e18) now credits the fair 1e23 HOME.
        address buyer = address(0xB0B);
        usdc.mint(buyer, 1000 * 1e6);
        vm.startPrank(buyer);
        usdc.approve(address(sale), 1000 * 1e6);
        sale.depositUSDC(1000 * 1e6);
        vm.stopPrank();
        uint256 got = home.balanceOf(buyer);
        console.log("patched: HOME received for 1000 USDC", got);
        assertEq(got, 100000 ether, "fair 1e23, not 1e11");
        assertEq(got, sale._computeTokensFixed(1000 * 1e6, sale.PRICE()), "matches the fixed quote");
        assertEq(usdc.balanceOf(address(sale)), 1000 * 1e6, "1000 USDC paid");
        assertEq(sale.sold(), 100000 ether, "sold records the fair amount");
    }

    /// The patched sale scales by the sale token's own decimals: 18 decimals gets x1e12,
    /// 8 decimals x1e2, and a 6-decimal token (same as USDC) is not scaled at all.
    function test_patched_scalesToSaleTokenDecimals() public {
        assertEq(_buy(18, 1000 * 1e6), 100000 ether, "18 decimals: 100000 tokens");
        assertEq(_buy(8, 1000 * 1e6), 100000 * 1e8, "8 decimals: 100000 tokens");
        assertEq(_buy(6, 1000 * 1e6), 100000 * 1e6, "6 decimals: 100000 tokens");
        // Small purchase: 1 USDC at 0.01 USDC per token buys 100 tokens.
        assertEq(_buy(18, 1e6), 100 ether, "1 USDC buys 100 tokens");
    }

    function _buy(uint8 dec, uint256 paid) internal returns (uint256) {
        MockToken usdc = new MockToken("USDC", "USDC", 6);
        MockToken token = new MockToken("T", "T", dec);
        PublicSale sale = new PublicSale(usdc, token);
        token.mint(address(sale), 1_000_000 * 10 ** uint256(dec));
        usdc.mint(address(this), paid);
        usdc.approve(address(sale), paid);
        sale.depositUSDC(paid);
        assertEq(usdc.balanceOf(address(sale)), paid, "USDC paid");
        return token.balanceOf(address(this));
    }
}

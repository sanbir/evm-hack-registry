// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidationSwap's ILiquidityPool
// interface uses the Twocrypto-NG signatures, get_dy(uint256,uint256,uint256) and
// exchange(uint256,uint256,uint256,uint256,address), and _swap passes address(this) as the
// receiver. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/66507-h-06-liquidation-failure-due-to-incorrect-interface-signatur.sol";

// Patch verification for finding 66507 (Regnum Aurum H-06, int128 Curve selectors against a
// uint256 Twocrypto-NG pool). The control (liquidation reverts on the original code) is the
// PoC's own test, test/66507-h-06-liquidation-failure-due-to-incorrect-interface-signatur_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66507PatchTest is Test {
    /// Same run, patched LiquidationSwap: liquidateBorrower no longer reverts, so the
    /// exploit's check that it reverted fails. The same liquidation call clears the debt
    /// and moves the 100 collateral to the stability pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LiquidationSwap swap = e.swap();
        StabilityPool stability = e.stability();
        address borrower = e.borrower();

        vm.expectRevert(bytes("liquidation should revert"));
        e.run();

        // The same call the exploit makes, now outside the require: it succeeds.
        (bool ok,) = address(swap).call(
            abi.encodeWithSignature("liquidateBorrower(address,uint256)", borrower, 1000 ether)
        );
        assertTrue(ok, "liquidation succeeds");
        assertEq(swap.debt(borrower), 0, "1000 debt cleared");
        assertEq(stability.seized(), 100 ether, "stability pool seized the 100 collateral");
        assertEq(e.collateral().balanceOf(address(stability)), 100 ether, "collateral moved");
        assertEq(e.collateral().balanceOf(address(swap)), 0, "nothing left on LiquidationSwap");
        assertEq(e.outToken().balanceOf(address(swap)), 1000 ether, "swap output went to the receiver");
        console2.log("patched debt after liquidation", swap.debt(borrower));
        console2.log("patched seized", stability.seized());
    }

    /// The patched swap still applies its guards: the output goes to LiquidationSwap itself,
    /// a partial liquidation swaps exactly the requested amount, and a zero quote still
    /// reverts with InvalidExchange.
    function test_patched_liquidationSwapsThroughTwocryptoNg() public {
        Token col = new Token("COL");
        Token out = new Token("OUT");
        TwocryptoNg pool = new TwocryptoNg(out, col);
        StabilityPool stability = new StabilityPool();
        LiquidationSwap swap = new LiquidationSwap(ILiquidityPool(address(pool)), col, stability);
        col.mint(address(swap), 40 ether);
        out.mint(address(pool), 1000 ether);
        swap.setDebt(address(0xA11CE), 250 ether);

        assertEq(swap.liquidityPool().get_dy(1, 0, 250 ether), 250 ether, "uint256 quote answers");

        swap.liquidateBorrower(address(0xA11CE), 250 ether);
        assertEq(swap.debt(address(0xA11CE)), 0, "debt cleared");
        assertEq(out.balanceOf(address(swap)), 250 ether, "250 OUT received by LiquidationSwap");
        assertEq(out.balanceOf(address(pool)), 750 ether, "pool paid out 250");
        assertEq(stability.seized(), 40 ether, "40 collateral seized");

        swap.setDebt(address(0xB0B), 1 ether);
        vm.expectRevert(LiquidationSwap.InvalidExchange.selector);
        swap.liquidateBorrower(address(0xB0B), 0);
        assertEq(swap.debt(address(0xB0B)), 1 ether, "zero-quote liquidation rejected");
    }
}

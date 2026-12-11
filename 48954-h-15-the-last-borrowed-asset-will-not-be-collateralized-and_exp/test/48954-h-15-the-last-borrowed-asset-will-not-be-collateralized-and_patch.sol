// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Position.openPosition()
// supplies the asset left on the contract after the borrow loop as collateral, as the
// Code4rena H-15 recommendation says. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and.sol";

// Patch verification for finding 48954 (Rubicon H-15: the last swapped asset is not
// collateralized). The control (the bug on the original code) is the PoC's own test,
// test/48954-h-15-the-last-borrowed-asset-will-not-be-collateralized-and_exp.sol.
//
// Run offline: forge test --offline -vv
contract LastAssetCollateralizedPatchTest is Test {
    /// Same attack, patched Position: the PoC's run() asserts the 0.7e18 free asset and
    /// now reverts, because nothing is left free. Replaying the same calls without the
    /// PoC's assertions shows the whole 1.7e18 is collateral and the position has a buffer.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Position position = e.position();
        BathQuote bath = e.bath();
        MockERC20 asset = e.asset();

        vm.expectRevert(bytes("0.7e18 free asset expected"));
        e.run();

        // The same two calls run() makes, from the same account.
        vm.startPrank(address(e));
        asset.approve(address(position), e.MARGIN());
        position.openPosition(e.MARGIN(), 17e17);
        vm.stopPrank();

        assertEq(position.freeAsset(), 0, "no free asset");
        assertEq(asset.balanceOf(address(position)), 0, "nothing left on Position");
        assertEq(bath.collatAsset(address(position)), 17e17, "margin + swapped asset are collateral");
        assertEq(position.supplied(), 17e17, "supplied bookkeeping");
        assertEq(bath.debtQuote(address(position)), 7e17, "same debt");
        // 1.7e18 * 0.7 - 0.7e18 = 0.49e18 of borrowing headroom instead of 0.
        assertEq(bath.liquidity(address(position)), 49e16, "liquidity buffer restored");
        emit log_named_decimal_uint("liquidity buffer", bath.liquidity(address(position)), 18);
    }

    /// An honest user with a different margin: the position opens, every unit of asset it
    /// holds is collateral, and the leftover headroom is the CF of the swapped asset.
    function test_patched_openPositionCollateralizesAllAsset() public {
        MockERC20 asset = new MockERC20("WBTC", "WBTC");
        MockERC20 quote = new MockERC20("USDC", "USDC");
        BathQuote bath = new BathQuote(asset, quote);
        Position position = new Position(bath, asset, quote);
        quote.mint(address(bath), 100e18);
        asset.mint(address(bath), 100e18);

        address alice = makeAddr("alice");
        asset.mint(alice, 5e18);
        vm.startPrank(alice);
        asset.approve(address(position), 5e18);
        position.openPosition(5e18, 17e17);
        vm.stopPrank();

        assertEq(asset.balanceOf(alice), 0, "margin taken");
        assertEq(bath.debtQuote(address(position)), 35e17, "borrowed 0.7 * 5");
        assertEq(bath.collatAsset(address(position)), 85e17, "5 margin + 3.5 swapped asset supplied");
        assertEq(position.supplied(), 85e17, "supplied bookkeeping");
        assertEq(position.borrowed(), 35e17, "borrowed bookkeeping");
        assertEq(asset.balanceOf(address(position)), 0, "nothing left free");
        assertEq(bath.liquidity(address(position)), 245e16, "8.5 * 0.7 - 3.5 = 2.45 headroom");
    }
}

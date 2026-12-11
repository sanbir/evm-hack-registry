// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter.borrowForCrossChain
// treats the relayed `_amount` as a common 18-decimal unit and rescales it to the
// destination token's own decimals before borrowing and transferring. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    Token,
    LErc20,
    CoreRouter
} from "../patch/src/test/58380-h-11-users-will-lose-funds-due-to-token-decimal-mismatches.sol";

// Patch verification for finding 58380 (LEND H-11, cross-chain borrow ignores token decimals).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58380-h-11-users-will-lose-funds-due-to-token-decimal-mismatches_exp.sol.
//
// Run offline: forge test --offline -vv
contract PoC_58380_LendDecimalMismatchPatch is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    uint256 internal constant SRC_AMOUNT = 1_000 * 1e18; // validated on source (18-dec)
    uint256 internal constant INTENDED_DEST = 1_000 * 1e6; // owed on dest (6-dec)

    /// Same attack, patched CoreRouter: the 1_000e18 relayed amount is paid out as
    /// 1_000e6 units of the 6-decimal token, so there is no excess for the sink.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        exp.run();

        Token usdc = exp.destUnderlying();
        uint256 received = usdc.balanceOf(address(exp)) + usdc.balanceOf(SINK);
        uint256 marketCash = usdc.balanceOf(address(exp.destLToken()));

        emit log_named_uint("delivered to borrower (6-dec units)", received);
        emit log_named_uint("overborrow routed to sink          ", usdc.balanceOf(SINK));
        emit log_named_uint("dest market cash left              ", marketCash);

        // The borrower gets exactly the 1_000 USDC the source chain validated, nothing more.
        assertEq(received, INTENDED_DEST, "borrower must receive exactly 1_000 USDC");
        assertEq(usdc.balanceOf(SINK), 0, "no overborrowed excess");
        // The destination market only lost the 1_000 USDC actually borrowed.
        assertEq(marketCash, SRC_AMOUNT * 2 - INTENDED_DEST, "market drained beyond 1_000 USDC");
    }

    /// The patched router still serves honest cross-chain borrows: the same relayed
    /// amount pays out 1_000 tokens on a 6-, 18- or 24-decimal destination token, and
    /// only the CrossChainRouter may call it.
    function test_patched_crossChainBorrowPaysDestUnits() public {
        assertEq(_borrowOn(6), 1_000 * 1e6, "6-dec dest");
        assertEq(_borrowOn(18), 1_000 * 1e18, "18-dec dest (unchanged)");
        assertEq(_borrowOn(24), 1_000 * 1e24, "24-dec dest");

        CoreRouter core = new CoreRouter();
        core.setCrossChainRouter(address(this));
        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("Access Denied"));
        core.borrowForCrossChain(address(0xBAD), SRC_AMOUNT, address(1), address(2));
    }

    function _borrowOn(uint8 destDecimals) internal returns (uint256) {
        Token t = new Token("Dest", "DST", destDecimals);
        LErc20 market = new LErc20(t);
        CoreRouter core = new CoreRouter();
        core.setCrossChainRouter(address(this));
        t.mint(address(market), 1_000 * 10 ** uint256(destDecimals) * 2);

        address borrower = address(0xB0B);
        core.borrowForCrossChain(borrower, SRC_AMOUNT, address(market), address(t));
        uint256 got = t.balanceOf(borrower);
        emit log_named_uint(string.concat("delivered on ", vm.toString(destDecimals), "-dec dest"), got);
        // the market paid out exactly what the borrower received
        assertEq(t.balanceOf(address(market)), 1_000 * 10 ** uint256(destDecimals), "market cash");
        return got;
    }
}

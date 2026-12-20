// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Multicall.click
// reverts Multicall__InvalidPayment unless supplied == getPrice() * amount,
// the equality check Bullas shipped in fixes-review commit 806a269.
// Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif.sol";

// Patch verification for finding 53453 (excess payment when the plugin price drops).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif_exp.sol.
//
// Run offline: cd 53453-h-01-excess-payment-when-plugin-owner-reduces-price-shieldif_exp && forge test --offline -vv
contract Finding53453PatchTest is Test {
    /// Same Exploit, patched Multicall: click(1, 100) reverts because 100 != 1,
    /// so the excess 99 is never retained.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.excess(), 0, "setup: no excess yet");
        assertFalse(e.harmed(), "setup: not harmed yet");

        vm.expectRevert(Multicall.Multicall__InvalidPayment.selector);
        e.run();

        assertEq(e.excess(), 0, "excess was recorded");
        assertFalse(e.harmed(), "harm flag was set");
    }

    /// An honest click that pays exactly getPrice() * amount still succeeds,
    /// and a short payment is refused the same way as an overpayment.
    function test_patched_exactPaymentStillClicks() public {
        Multicall m = new Multicall();
        assertEq(m.plugin().getPrice(), 1, "plugin price");

        m.click(1, 1);
        assertEq(m.retained(), 0, "exact payment of 1 retained nothing");

        m.click(3, 3);
        assertEq(m.retained(), 0, "exact payment of 3 retained nothing");

        vm.expectRevert(Multicall.Multicall__InvalidPayment.selector);
        m.click(1, 100);
        assertEq(m.retained(), 0, "overpay did not write retained");

        vm.expectRevert(Multicall.Multicall__InvalidPayment.selector);
        m.click(1, 0);
        assertEq(m.retained(), 0, "underpay did not write retained");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PegStabilityModule's
// conversion price `priceScale` is 10**underlying.decimals() (the 1:1 peg value Euler
// documents for CONVERSION_PRICE after its fix, commits f97807d8 / d976be34) instead
// of the hard-coded 18-decimal 1e18. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/35943-pegstabilitymodule-assumes-underlying-has-18-decimals-spearb.sol";

// Patch verification for finding 35943 (PegStabilityModule assumes the underlying has
// 18 decimals). The control (the attack succeeds on the original code) is the PoC's own
// test, test/35943-pegstabilitymodule-assumes-underlying-has-18-decimals-spearb_exp.sol.
//
// Run offline: forge test --offline -vv
contract PegStabilityModulePatchTest is Test {
    uint256 constant RESERVE = 1_000_000e6;

    /// Same attack, patched PSM: 1_000_000e6 synth wei (0.000001 eUSD) quotes as 1 USDC
    /// unit, not 1_000_000e6, so the PoC's own `require(quoted == RESERVE, "quote")`
    /// reverts and the reserve never leaves the module.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Underlying usdc = e.underlying();
        PegStabilityModule psm = e.psm();
        assertEq(psm.priceScale(), 1e6, "conversion price is 10**6 for USDC");
        assertEq(usdc.balanceOf(address(psm)), RESERVE, "setup: PSM holds 1,000,000 USDC");

        vm.expectRevert(bytes("quote"));
        e.run();

        // The reserve is untouched and the attacker holds nothing.
        assertEq(usdc.balanceOf(address(psm)), RESERVE, "reserve intact");
        assertEq(usdc.balanceOf(address(e)), 0, "attacker got no USDC");
        assertEq(e.received(), 0, "no swap recorded");
        // The same input now quotes at its fair value: 1 unit, not the whole reserve.
        assertEq(psm.quoteToUnderlyingGivenIn(e.SYNTH_IN()), 1, "fair quote of 0.000001 eUSD");
    }

    /// The PSM still serves honest users: 1 eUSD (1e18 wei) redeems for exactly 1 USDC
    /// (1e6 units), and the reserve moves by that amount only.
    function test_patched_redeemsOneSynthForOneUsdc() public {
        Underlying usdc = new Underlying();
        Synth synth = new Synth(usdc);
        PegStabilityModule psm = new PegStabilityModule(synth, usdc);
        synth.setBurner(address(psm));
        usdc.mint(address(psm), RESERVE);

        // Buy 100 eUSD at the human peg (100 USDC), then redeem all of it at the PSM.
        usdc.mint(address(this), 100e6);
        usdc.approve(address(synth), 100e6);
        synth.buyFair(100e18);
        assertEq(psm.quoteToUnderlyingGivenIn(1e18), 1e6, "1 eUSD quotes as 1 USDC");

        uint256 out = psm.swapToUnderlyingGivenIn(100e18, address(this));
        assertEq(out, 100e6, "100 eUSD redeems for 100 USDC");
        assertEq(usdc.balanceOf(address(this)), 100e6, "redeemer holds 100 USDC");
        assertEq(synth.balanceOf(address(this)), 0, "synth burned");
        assertEq(usdc.balanceOf(address(psm)), RESERVE - 100e6, "reserve down by 100 USDC only");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeVault.getOwedFee subtracts the
// fee growth values in unchecked math and skips the accrual only when they are equal, as the
// Cantina recommendation and Uniswap V3's Position.update do. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/40714-getowedfee-can-incorrectly-return-zero-because-of-fee-growth.sol";

// Patch verification for finding 40714 (Particle getOwedFee drops wrapped fee growth to 0).
// The control (the LP is paid 0 on the original code) is the PoC's own test,
// test/40714-getowedfee-can-incorrectly-return-zero-because-of-fee-growth_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40714PatchTest is Test {
    uint256 internal constant Q128 = 0x100000000000000000000000000000000;
    uint256 internal constant FAIR = 3e18 - 1; // 3e18 delta at liquidity = type(uint128).max

    /// Same run, patched vault: close pays the LP the wrapped-growth fee, so the run's check
    /// that the LP was paid 0 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Stack s = e.stack();
        FeeVault vault = s.vault();
        MockToken token = s.token();

        vm.expectRevert(bytes("paid"));
        e.run();

        // Rolled back: nothing minted, nothing kept on the vault.
        assertEq(vault.paid(), 0, "run rolled back");
        assertEq(token.balanceOf(address(vault)), 0, "vault holds nothing");

        // The same close the exploit drives, on the patched vault: the LP receives the full
        // fee and the vault keeps nothing.
        s.go();
        assertEq(vault.paid(), FAIR, "owed fee across the wrap");
        assertEq(token.balanceOf(address(s.lp())), FAIR, "LP paid");
        assertEq(token.balanceOf(address(vault)), 0, "vault forwarded the fee");
        console2.log("patched paid to LP");
        console2.log(uint256(vault.paid()));
    }

    /// The patched getOwedFee still prices ordinary (non-wrapped) growth exactly as before,
    /// returns 0 when nothing accrued, handles token1 the same way, and agrees with the
    /// reference unchecked formula.
    function test_patched_owedFeeStillCorrect() public {
        Stack s = new Stack(false);
        FeeVault vault = s.vault();
        uint128 liq = 1e18;

        // Ordinary growth: last 1 * Q128, now 3 * Q128 -> 2 tokens per unit of liquidity.
        (uint128 o0, uint128 o1) = vault.getOwedFee(3 * Q128, 5 * Q128, Q128, 4 * Q128, liq);
        assertEq(o0, 2e18, "token0 ordinary growth");
        assertEq(o1, 1e18, "token1 ordinary growth");

        // No growth: nothing owed.
        (o0, o1) = vault.getOwedFee(7 * Q128, 9 * Q128, 7 * Q128, 9 * Q128, liq);
        assertEq(o0, 0, "token0 no growth");
        assertEq(o1, 0, "token1 no growth");

        // Wrapped growth on both tokens: the same 3e18 delta at full liquidity.
        uint256 last = type(uint256).max - 1e18 + 1;
        (o0, o1) = vault.getOwedFee(2e18, 2e18, last, last, type(uint128).max);
        assertEq(o0, FAIR, "token0 across the wrap");
        assertEq(o1, FAIR, "token1 across the wrap");
        assertEq(o0, vault.getOwedFeeFixed(2e18, last, type(uint128).max), "matches unchecked reference");
    }
}

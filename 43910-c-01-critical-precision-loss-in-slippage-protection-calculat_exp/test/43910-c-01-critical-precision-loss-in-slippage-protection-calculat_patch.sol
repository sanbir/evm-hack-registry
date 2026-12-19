// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): swapInputForUlti scales
// expected ULTI by 1e18 instead of 18, the fix ULTI shipped after Pashov C-01.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/43910-c-01-critical-precision-loss-in-slippage-protection-calculat.sol";

// Patch verification for finding 43910 (ULTI slippage floor scaled by 18 instead of 1e18).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43910-c-01-critical-precision-loss-in-slippage-protection-calculat_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43910PatchTest is Test {
    /// Same attack, patched vault: the 1e18 floor is 99.01 ULTI, the sandwiched
    /// fill of 0.001 ULTI reverts, and the vault keeps its 100 input tokens.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token inputToken = e.inputToken();
        UltiVault vault = e.vault();

        uint256 vaultBefore = inputToken.balanceOf(address(vault));
        uint256 attackerBefore = inputToken.balanceOf(address(e));
        assertEq(vaultBefore, 100 ether, "setup: vault holds the 100 token reserve");

        vm.expectRevert(bytes("slippage"));
        e.run();

        assertEq(inputToken.balanceOf(address(vault)), vaultBefore, "vault reserve intact");
        assertEq(inputToken.balanceOf(address(e)), attackerBefore, "attacker extracted nothing");
        assertEq(e.extracted(), 0, "extracted stays 0");
        assertEq(vault.lastOut(), 0, "no fill recorded");
        emit log_named_uint("patched: vault input", inputToken.balanceOf(address(vault)));
        emit log_named_uint("patched: attacker input", inputToken.balanceOf(address(e)));
    }

    /// An honest swap of the vault's reserve still pays ULTI. A 10-token swap
    /// against the starting 10000/10000 pool stays inside the 0.99 percent floor.
    function test_patched_honestSwapStillPaysUlti() public {
        Token inputToken = new Token("IN");
        Token ulti = new Token("ULTI");
        Pool pool = new Pool(inputToken, ulti, 10_000 ether, 10_000 ether);
        inputToken.mint(address(pool), 10_000 ether);
        ulti.mint(address(pool), 10_000 ether);
        UltiVault vault = new UltiVault(inputToken, ulti, pool);

        uint256 amountIn = 10 ether;
        inputToken.mint(address(vault), amountIn);

        uint256 expected = amountIn * 1e18 / 1 ether;
        uint256 minInternal = expected * (10000 - 99) / 10000;
        uint256 out = vault.swapInputForUlti(amountIn, 1, 1 ether, block.timestamp);

        emit log_named_uint("honest: min", vault.lastMin());
        emit log_named_uint("honest: out", out);
        assertEq(vault.lastMin(), minInternal, "1e18 floor");
        assertEq(minInternal, 9.901 ether, "10 tokens * 0.9901");
        assertGt(out, minInternal, "fill clears the floor");
        assertEq(ulti.balanceOf(address(this)), out, "caller received ULTI");
        assertEq(inputToken.balanceOf(address(vault)), 0, "vault spent the 10 tokens");
        assertEq(vault.lastOut(), out, "fill recorded");
    }
}

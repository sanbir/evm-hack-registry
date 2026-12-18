// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SwapVault.swapTokensMulti takes
// amountOutMinimum from the caller's calldata instead of quoting the live pool inside the swap,
// the fix Derby shipped for Sherlock H-13 (SwapInOut.amountOutMin). The Exploit sends the same
// calldata as before (it reaches the old selector through ISwapVaultV1, because the patched
// vault no longer has it).
import "../patch/src/test/12295-h-13-vault-executes-swaps-without-slippage-protection-sherlo.sol";

// Patch verification for finding 12295 (vault executes swaps without slippage protection).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/12295-h-13-vault-executes-swaps-without-slippage-protection-sherlo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding12295PatchTest is Test {
    uint256 constant FAIR_OUT = uint256(500 ether) * 1000 / 1500; // 333.3 TOKEN_OUT

    /// Same attack, patched vault: the self-quoting swapTokensMulti(uint256) entry point is gone,
    /// so the vault swap reverts and the whole sandwich (both searcher legs) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token tin = e.tokenIn();
        Token tout = e.tokenOut();
        UniRouter router = e.router();
        SwapVault vault = e.vault();

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(tin.balanceOf(address(vault)), 500 ether, "vault keeps its 500 TOKEN_IN");
        assertEq(tout.balanceOf(address(vault)), 0, "vault was not filled at a bad price");
        assertEq(tin.balanceOf(address(e)), 333 ether, "searcher capital unchanged: no profit");
        assertEq(e.profit(), 0, "no profit recorded");
        assertEq(router.reserveIn(), 1000 ether, "pool untouched");
        assertEq(router.reserveOut(), 1000 ether, "pool untouched");
    }

    /// The real protection: an honest caller quotes before the transaction and passes that floor.
    /// When a searcher sells 333 TOKEN_IN first, the vault's swap reverts instead of filling 204.6.
    function test_patched_sandwichedSwapRevertsOnCallerFloor() public {
        Exploit e = new Exploit();
        Token tin = e.tokenIn();
        Token tout = e.tokenOut();
        UniRouter router = e.router();
        SwapVault vault = e.vault();

        // Off-chain quote on the untouched pool, with 1% slippage tolerance.
        uint256 minOut = router.quoteExactInput("", 500 ether) * 99 / 100;
        assertEq(router.quoteExactInput("", 500 ether), FAIR_OUT, "fair quote");

        // Front-run: the searcher sells 333 TOKEN_IN into the pool.
        tin.mint(address(this), 333 ether);
        router.sellTokenIn(333 ether, address(this));
        uint256 sandwiched = router.quoteExactInput("", 500 ether);
        emit log_named_uint("fill after front-run", sandwiched);
        assertLt(sandwiched, minOut, "front-run pushes the fill below the floor");

        vm.expectRevert(bytes("Too little received"));
        vault.swapTokensMulti(500 ether, minOut);

        assertEq(tin.balanceOf(address(vault)), 500 ether, "vault keeps its TOKEN_IN");
        assertEq(tout.balanceOf(address(vault)), 0, "no bad fill");
    }

    /// Honest use still works: on an untouched pool the vault swaps 500 TOKEN_IN for the fair
    /// 333.3 TOKEN_OUT with the caller's floor, and returns the amount received.
    function test_patched_swapWithCallerFloorFillsFair() public {
        Exploit e = new Exploit();
        SwapVault vault = e.vault();
        uint256 minOut = e.router().quoteExactInput("", 500 ether);

        uint256 got = vault.swapTokensMulti(500 ether, minOut);

        assertEq(got, FAIR_OUT, "fair fill");
        assertEq(e.tokenOut().balanceOf(address(vault)), FAIR_OUT, "vault received the output");
        assertEq(e.tokenIn().balanceOf(address(vault)), 0, "vault sold its TOKEN_IN");
        assertEq(e.tokenIn().balanceOf(address(e)), 333 ether, "searcher untouched");
        emit log_named_uint("vault got", got);
    }
}

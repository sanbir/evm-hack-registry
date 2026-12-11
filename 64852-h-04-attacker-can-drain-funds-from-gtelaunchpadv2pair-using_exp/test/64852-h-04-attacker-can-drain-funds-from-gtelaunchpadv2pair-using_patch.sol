// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GTELaunchpadV2Pair.swap()
// subtracts the accrued launchpad fees from the measured balances before it infers
// amountIn and checks K, as the audit recommends. Everything else is the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/64852-h-04-attacker-can-drain-funds-from-gtelaunchpadv2pair-using.sol";

// Patch verification for finding 64852 (Code4rena 2025-08 GTE, H-04).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64852-h-04-attacker-can-drain-funds-from-gtelaunchpadv2pair-using_exp.sol.
//
// Run offline: forge test --offline -vv
contract SwapFeeDrainPatchTest is Test {
    uint256 constant SEED = 1_000_000e18;
    uint112 constant FEE0 = 50_000e18;

    function _seededPair() internal returns (MockERC20 t0, MockERC20 t1, GTELaunchpadV2Pair pair) {
        t0 = new MockERC20("Base", "BASE");
        t1 = new MockERC20("Quote", "QUOTE");
        pair = new GTELaunchpadV2Pair();
        pair.initialize(address(t0), address(t1), address(0xBEEF));
        t0.mint(address(this), SEED + FEE0);
        t1.mint(address(this), SEED);
        pair.seed(SEED + FEE0, SEED, FEE0, 0);
    }

    /// Same attack, patched pair: with the fees taken out of the balance, a swap that
    /// sends nothing in has amount0In == 0 and reverts INSUFFICIENT_INPUT_AMOUNT.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token0 = e.token0();
        GTELaunchpadV2Pair pair = e.pair();

        vm.expectRevert(bytes("INSUFFICIENT_INPUT_AMOUNT"));
        e.run();
        assertEq(e.drained(), 0, "nothing drained");
        assertEq(token0.balanceOf(address(e)), 0, "attacker holds no token0");
        assertEq(token0.balanceOf(address(pair)), 0, "whole run rolled back");

        // The same free swap against a seeded pair, step by step: it reverts and the
        // pair keeps its reserves and the fee inventory owed to the distributor.
        (MockERC20 t0,, GTELaunchpadV2Pair p) = _seededPair();
        uint256 amount0Out = (uint256(FEE0) * 997) / 1000; // 49,850e18, as in the PoC
        vm.expectRevert(bytes("INSUFFICIENT_INPUT_AMOUNT"));
        p.swap(amount0Out, 0, address(this), "");

        (uint112 r0, uint112 r1,) = p.getReserves();
        assertEq(r0, SEED, "reserve0 intact");
        assertEq(r1, SEED, "reserve1 intact");
        assertEq(t0.balanceOf(address(p)), SEED + FEE0, "pair keeps reserves + fees");
        assertEq(p.accruedLaunchpadFee0(), FEE0, "fees still owed to distributor");
        assertEq(t0.balanceOf(address(this)), 0, "caller got no token0");

        // Even taking only 1 wei of the fee inventory for free is rejected.
        vm.expectRevert(bytes("INSUFFICIENT_INPUT_AMOUNT"));
        p.swap(1, 0, address(this), "");
    }

    /// An honest token1 -> token0 swap still works at the Uniswap V2 price over the
    /// fee-exclusive reserves, and the accrued fees stay in the pair untouched.
    function test_patched_honestSwapStillWorks() public {
        (MockERC20 t0, MockERC20 t1, GTELaunchpadV2Pair pair) = _seededPair();
        address user = address(0xA11CE);
        uint256 amountIn = 1_000e18;
        t1.mint(user, amountIn);

        (uint112 r0, uint112 r1,) = pair.getReserves();
        uint256 inWithFee = amountIn * 997;
        uint256 amountOut = (inWithFee * r0) / (uint256(r1) * 1000 + inWithFee);

        vm.startPrank(user);
        t1.transfer(address(pair), amountIn);
        pair.swap(amountOut, 0, user, "");
        vm.stopPrank();

        assertEq(t0.balanceOf(user), amountOut, "user received the quoted token0");
        (uint112 n0, uint112 n1,) = pair.getReserves();
        assertEq(n0, r0 - amountOut, "reserve0 decreased by amountOut");
        assertEq(n1, r1 + amountIn, "reserve1 increased by amountIn");
        assertEq(t0.balanceOf(address(pair)) - n0, FEE0, "accrued fee0 still held apart");
        assertEq(pair.accruedLaunchpadFee0(), FEE0, "fee accounting unchanged");
        emit log_named_uint("honest token0 out", amountOut);

        // Asking for one wei more than the K-respecting quote fails.
        t1.mint(user, amountIn);
        (r0, r1,) = pair.getReserves();
        inWithFee = amountIn * 997;
        uint256 quote = (inWithFee * r0) / (uint256(r1) * 1000 + inWithFee);
        vm.startPrank(user);
        t1.transfer(address(pair), amountIn);
        vm.expectRevert(bytes("K"));
        pair.swap(quote + 1e15, 0, user, "");
        vm.stopPrank();
    }
}

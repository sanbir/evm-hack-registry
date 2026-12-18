// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import "./ArbitrumBaseSwapper_exp.sol"; // BaseSwapperAttack + the PoC's addresses and constants

// Patch verification for the BaseSwapperUniswapV3 drain (Arbitrum, Aug 2025).
//
// The fix (patch/fix.diff): swapExactTokensForTokens() and swapTokensForExactTokens() only
// accept calls from `swapper` (the Deri Swapper, set by the admin through setSwapper()), and
// swapTokensForExactTokens() refunds `amount1 - amountIn` instead of the contract's whole
// token1 balance. patch/runtime/<address>.hex is the patched source compiled with the on-chain
// contract's exact compiler settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-08-ArbitrumBaseSwapper_exp --match-path test/ArbitrumBaseSwapper_patch.sol -vv

interface IPatchedBaseSwapper {
    function admin() external view returns (address);
    function swapper() external view returns (address);
    function setSwapper(address swapper_) external;
    function swapExactTokensForTokens(address recipient, address token1, address token2, uint256 amount1, uint256 amount2)
        external
        payable
        returns (uint256 result1, uint256 result2);
    function swapTokensForExactTokens(address recipient, address token1, address token2, uint256 amount1, uint256 amount2)
        external
        payable
        returns (uint256 result1, uint256 result2);
}

contract ArbitrumBaseSwapperPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xb5eff2a863c9b42d823919368a467f26a2648559.hex";
    IPatchedBaseSwapper constant SWAPPER = IPatchedBaseSwapper(BASE_SWAPPER);
    // admin() of BaseSwapperUniswapV3 (Admin.sol slot 0), read on Arbitrum with `cast storage`.
    // The local fork snapshot never captured this slot, so the tests that need the admin write it back.
    address constant REAL_ADMIN = 0x716Ca912728505438eeb118Db014104CC74E6f0d;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8547", 366_279_193);
        vm.label(BASE_SWAPPER, "BaseSwapperUniswapV3");
        vm.label(VICTIM_TOKEN, "DERI");
        vm.label(USDC_TOKEN, "USDC");
    }

    function _applyPatch() internal {
        vm.etch(BASE_SWAPPER, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _setRealAdmin() internal {
        vm.store(BASE_SWAPPER, bytes32(uint256(0)), bytes32(uint256(uint160(REAL_ADMIN))));
        assertEq(SWAPPER.admin(), REAL_ADMIN);
    }

    /// Control: on the original code the attack drains the swapper and nets ~0.0485 ETH.
    function test_vulnerable_exploitDrainsSwapper() public {
        uint256 before = IERC20(VICTIM_TOKEN).balanceOf(BASE_SWAPPER);
        BaseSwapperAttack exploit = new BaseSwapperAttack();
        exploit.run();
        emit log_named_decimal_uint("vulnerable: swapper DERI before", before, 18);
        emit log_named_decimal_uint("vulnerable: swapper DERI after", IERC20(VICTIM_TOKEN).balanceOf(BASE_SWAPPER), 18);
        emit log_named_decimal_uint("vulnerable: attacker ETH profit", address(exploit).balance, 18);
        assertEq(before, MAX_VICTIM_TOKEN_IN);
        assertEq(IERC20(VICTIM_TOKEN).balanceOf(BASE_SWAPPER), 0, "swapper drained");
        assertGt(address(exploit).balance, 0.048 ether, "attacker profit");
    }

    /// Same attack against the patched code: the swap call reverts, nothing leaves the swapper.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 before = IERC20(VICTIM_TOKEN).balanceOf(BASE_SWAPPER);
        BaseSwapperAttack exploit = new BaseSwapperAttack();

        vm.expectRevert(bytes("Only swapper"));
        exploit.run();

        emit log_named_decimal_uint("patched: swapper DERI after", IERC20(VICTIM_TOKEN).balanceOf(BASE_SWAPPER), 18);
        emit log_named_decimal_uint("patched: attacker ETH", address(exploit).balance, 18);
        assertEq(IERC20(VICTIM_TOKEN).balanceOf(BASE_SWAPPER), before, "swapper keeps its DERI");
        assertEq(IERC20(VICTIM_TOKEN).balanceOf(address(exploit)), 0, "no DERI for the attacker");
        assertEq(address(exploit).balance, 0, "no ETH profit");

        // Still blocked once the admin has configured the real caller.
        _setRealAdmin();
        vm.prank(REAL_ADMIN);
        SWAPPER.setSwapper(makeAddr("deriSwapper"));
        vm.expectRevert(bytes("Only swapper"));
        exploit.run();
        assertEq(IERC20(VICTIM_TOKEN).balanceOf(BASE_SWAPPER), before, "swapper keeps its DERI");
    }

    /// Deri's flow still works: the Swapper funds the base swapper, then calls it. The exact-output
    /// swap refunds only the unspent part of that deposit, and the exact-input swap still pays out;
    /// the 472,997.6 DERI already sitting in the swapper is never touched.
    function test_patched_swapperFlowRefundsOnlyUnspentInput() public {
        _applyPatch();
        _setRealAdmin();
        address deriSwapper = makeAddr("deriSwapper");
        address user = makeAddr("user");

        vm.prank(makeAddr("stranger"));
        vm.expectRevert(); // OnlyAdmin()
        SWAPPER.setSwapper(deriSwapper);

        vm.prank(REAL_ADMIN);
        SWAPPER.setSwapper(deriSwapper);
        assertEq(SWAPPER.swapper(), deriSwapper);

        uint256 standing = IERC20(VICTIM_TOKEN).balanceOf(BASE_SWAPPER);
        deal(VICTIM_TOKEN, deriSwapper, 1100 ether);

        // swapBXForExactB0-style: deposit max 1000 DERI, ask for exactly 100 USDC units.
        vm.startPrank(deriSwapper);
        IERC20(VICTIM_TOKEN).transfer(BASE_SWAPPER, 1000 ether);
        (uint256 spent, uint256 got) =
            SWAPPER.swapTokensForExactTokens(user, VICTIM_TOKEN, USDC_TOKEN, 1000 ether, EXACT_USDC_OUT);
        vm.stopPrank();

        emit log_named_decimal_uint("exact-output: DERI spent", spent, 18);
        emit log_named_decimal_uint("exact-output: DERI refunded to user", IERC20(VICTIM_TOKEN).balanceOf(user), 18);
        assertEq(got, EXACT_USDC_OUT);
        assertGt(spent, 0);
        assertLt(spent, 1000 ether);
        assertEq(IERC20(USDC_TOKEN).balanceOf(user), EXACT_USDC_OUT, "user gets the exact output");
        assertEq(IERC20(VICTIM_TOKEN).balanceOf(user), 1000 ether - spent, "refund = unspent input only");
        assertEq(IERC20(VICTIM_TOKEN).balanceOf(BASE_SWAPPER), standing, "standing balance untouched");

        // swapExactB0ForBX-style: deposit 10 USDC, swap all of it for DERI. (The fork snapshot
        // holds the USDC -> WETH -> DERI path that setPath() stored; the reverse key was never read.
        // It also misses the swapper's USDC allowance to the router that setPath() granted; on
        // Arbitrum allowance(swapper, router) is still ~type(uint256).max, so restore that approval.)
        vm.prank(BASE_SWAPPER);
        IERC20(USDC_TOKEN).approve(UNISWAP_V3_ROUTER, type(uint256).max);
        deal(USDC_TOKEN, deriSwapper, 10e6);
        uint256 userDeriBefore = IERC20(VICTIM_TOKEN).balanceOf(user);
        vm.startPrank(deriSwapper);
        IERC20(USDC_TOKEN).transfer(BASE_SWAPPER, 10e6);
        (, uint256 deriOut) = SWAPPER.swapExactTokensForTokens(user, USDC_TOKEN, VICTIM_TOKEN, 10e6, 1);
        vm.stopPrank();

        emit log_named_decimal_uint("exact-input: DERI for 10 USDC", deriOut, 18);
        assertGt(deriOut, 0);
        assertEq(IERC20(VICTIM_TOKEN).balanceOf(user), userDeriBefore + deriOut, "user gets the output");
        assertEq(IERC20(USDC_TOKEN).balanceOf(BASE_SWAPPER), 0, "the deposit is fully spent");
        assertEq(IERC20(VICTIM_TOKEN).balanceOf(BASE_SWAPPER), standing, "standing balance untouched");
    }
}

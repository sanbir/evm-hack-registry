// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.19;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-Swerve.sol";

// Patch verification for the Swerve swUSD pool drain (Ethereum, 2026-12-28).
//
// The fix (patch/fix.diff): the pool contract, YPoolDelegator, routes exchange() and
// exchange_underlying() through a check that the virtual price (invariant D per LP token) is not
// lower after the swap than before it. The pool logic it delegates to stores the bought coin's
// balance rounded down to a whole token unit; once USDC is pressed to a few units, that rounding
// removes up to 13% of D per swap, and the next add_liquidity is minted LP against the deflated D.
//
// patch/runtime/<address>.hex is the patched YPoolDelegator source compiled with the on-chain
// contract's exact settings (the original source reproduces the deployed bytecode, so the patched
// runtime differs only by the fix); crypto-training's scripts/build-poc-patch.mjs builds it, and it
// is the same code the EVM Playground runs in "Patched" mode. vm.etch replaces only the code, so
// the pool's storage (balances, A, fee, LP token) is preserved.
//
// Run offline, from this folder: bash ../_shared/run-poc/run_poc.sh 2026-12-Swerve_exp -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
}

interface IPool {
    function exchange(int128 i, int128 j, uint256 dx, uint256 min_dy) external;
    function add_liquidity(uint256[4] calldata amounts, uint256 min_mint_amount) external;
    function remove_liquidity(uint256 amount, uint256[4] calldata min_amounts) external;
    function get_virtual_price() external view returns (uint256);
}

address constant POOL = 0x329239599afB305DA0A2eC69c58F8a6697F9F88d; // Swerve swUSD pool (YPoolDelegator)
address constant LP = 0x77C6E4a580c0dCE4E5c7a17d0bc077188a83A059; // swUSD LP token
address constant DAI = 0x6B175474E89094C44Da98b954EedeAC495271d0F;
address constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
address constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7;
address constant TUSD = 0x0000000000085d4780B73119b644AE5ecd22b376;

contract Swerve_patch is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x329239599afb305da0a2ec69c58f8a6697f9f88d.hex";

    // per-coin loss of the pool in the incident transaction (same figures as test/Swerve_exp.sol)
    uint256 constant DRAIN_DAI = 18_066_693_338_385_446_524_926;
    uint256 constant DRAIN_USDC = 18_325_299_122;
    uint256 constant DRAIN_USDT = 23_811_738_209;
    uint256 constant DRAIN_TUSD = 110_700_000_000_000_000_000;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 26_728_077); // parent of the attack block
        vm.label(POOL, "Swerve swUSD pool");
        vm.label(LP, "swUSD LP");
    }

    function _applyPatch() internal {
        vm.etch(POOL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _holdings() internal view returns (uint256[4] memory h) {
        h[0] = IToken(DAI).balanceOf(POOL);
        h[1] = IToken(USDC).balanceOf(POOL);
        h[2] = IToken(USDT).balanceOf(POOL);
        h[3] = IToken(TUSD).balanceOf(POOL);
    }

    // USDT returns no data from approve, so call it low-level
    function _approve(address token, address spender, uint256 amount) internal {
        (bool ok,) = token.call(abi.encodeWithSignature("approve(address,uint256)", spender, amount));
        require(ok, "approve failed");
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-Swerve.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original pool the exploit takes the incident's per-coin amounts.
    function test_vulnerable_exploitDrainsPool() public {
        uint256[4] memory pre = _holdings();
        uint256 vpBefore = IPool(POOL).get_virtual_price();

        Exploit exploit = new Exploit();
        exploit.run();

        uint256[4] memory post = _holdings();
        assertEq(pre[0] - post[0], DRAIN_DAI, "DAI drain");
        assertEq(pre[1] - post[1], DRAIN_USDC, "USDC drain");
        assertEq(pre[2] - post[2], DRAIN_USDT, "USDT drain");
        assertEq(pre[3] - post[3], DRAIN_TUSD, "TUSD drain");
        emit log_named_decimal_uint("vulnerable: attacker ETH", address(exploit).balance, 18);
        emit log_named_decimal_uint("vulnerable: virtual price before", vpBefore, 18);
        emit log_named_decimal_uint("vulnerable: virtual price after", IPool(POOL).get_virtual_price(), 18);
        assertGe(address(exploit).balance, 37.75 ether, "attacker ETH");
        assertLt(IPool(POOL).get_virtual_price(), vpBefore, "LPs are left with less per token");
    }

    /// Patched pool: the same exploit reverts at the first swap that lowers the invariant.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[4] memory pre = _holdings();
        uint256 vpBefore = IPool(POOL).get_virtual_price();
        uint256 supplyBefore = IToken(LP).totalSupply();

        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("swap lowers the invariant"));
        exploit.run();

        uint256[4] memory post = _holdings();
        assertEq(post[0], pre[0], "pool DAI untouched");
        assertEq(post[1], pre[1], "pool USDC untouched");
        assertEq(post[2], pre[2], "pool USDT untouched");
        assertEq(post[3], pre[3], "pool TUSD untouched");
        assertEq(IToken(LP).totalSupply(), supplyBefore, "no LP minted");
        assertEq(IPool(POOL).get_virtual_price(), vpBefore, "virtual price unchanged");
        assertEq(address(exploit).balance, 0, "attacker gets nothing");
        emit log_named_decimal_uint("patched: attacker ETH", address(exploit).balance, 18);
    }

    // ------------------------------------------------------------------
    // Honest use of the patched pool
    // ------------------------------------------------------------------

    /// Ordinary swaps return exactly what the original code returns, and deposits and
    /// withdrawals (untouched by the fix) still work.
    function test_patched_swapsAndLiquidityStillWork() public {
        address user = makeAddr("honest user"); // not a low address: TUSD treats those as redemption addresses
        deal(DAI, user, 20_000 ether);
        deal(USDT, user, 5_000e6);
        vm.startPrank(user);
        _approve(DAI, POOL, type(uint256).max);
        _approve(USDT, POOL, type(uint256).max);
        _approve(USDC, POOL, type(uint256).max);
        vm.stopPrank();

        // the same two swaps on the original code, for comparison
        uint256 snap = vm.snapshotState();
        (uint256 usdcOrig, uint256 daiOrig) = _twoSwaps(user);
        vm.revertToState(snap);

        _applyPatch();
        uint256 vp0 = IPool(POOL).get_virtual_price();
        (uint256 usdcPatched, uint256 daiPatched) = _twoSwaps(user);
        assertEq(usdcPatched, usdcOrig, "1,000 DAI -> USDC: same output as the original code");
        assertEq(daiPatched, daiOrig, "5,000 USDT -> DAI: same output as the original code");
        assertGt(usdcPatched, 990e6, "about 1,000 USDC out");
        uint256 vp1 = IPool(POOL).get_virtual_price();
        assertGe(vp1, vp0, "swap fees raise the virtual price");
        emit log_named_decimal_uint("patched: USDC for 1,000 DAI", usdcPatched, 6);
        emit log_named_decimal_uint("patched: DAI for 5,000 USDT", daiPatched, 18);

        // deposit and withdraw go through the fallback exactly as before
        vm.startPrank(user);
        IPool(POOL).add_liquidity([uint256(10_000 ether), 0, 0, 0], 0);
        uint256 lp = IToken(LP).balanceOf(user);
        assertGt(lp, 9_000 ether, "LP minted for 10,000 DAI");
        uint256 daiBefore = IToken(DAI).balanceOf(user);
        IPool(POOL).remove_liquidity(lp, [uint256(0), 0, 0, 0]);
        vm.stopPrank();
        assertEq(IToken(LP).balanceOf(user), 0, "LP burned");
        assertGt(IToken(DAI).balanceOf(user), daiBefore, "DAI returned");
        assertGe(IPool(POOL).get_virtual_price(), vp1, "virtual price did not fall");
        emit log_named_decimal_uint("patched: LP minted for 10,000 DAI", lp, 18);
    }

    function _twoSwaps(address user) internal returns (uint256 usdcOut, uint256 daiOut) {
        vm.startPrank(user);
        uint256 usdc0 = IToken(USDC).balanceOf(user);
        IPool(POOL).exchange(0, 1, 1_000 ether, 0); // DAI -> USDC
        usdcOut = IToken(USDC).balanceOf(user) - usdc0;
        uint256 dai0 = IToken(DAI).balanceOf(user);
        IPool(POOL).exchange(2, 0, 5_000e6, 0); // USDT -> DAI
        daiOut = IToken(DAI).balanceOf(user) - dai0;
        vm.stopPrank();
    }
}

// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
// The attack is the PoC's own contract, unchanged; it runs against both versions of the pool.
import {BalancerV1BPoolAttack} from "./BalancerV1BPool_exp.sol";

// Patch verification for the Balancer V1 BPool joinswapPoolAmountOut rounding drain (Aug 2026).
//
// The fix (patch/fix.diff): joinswapPoolAmountOut and exitswapPoolAmountIn, the single-token
// functions that compute a token amount from a caller-chosen BPT amount, are removed from
// BPool.sol. This is the part of Balancer's change to its maintained V1 BPool code
// (balancer/cow-amm commit d14017082f, "avoid single-token math precision issues", which removed
// all four single-token joins/exits) that addresses this bug. The patched runtime in patch/runtime/<address>.hex
// is the patched source compiled with the on-chain contract's exact compiler settings; it is
// built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2026-08-BalancerV1BPool_exp --match-path test/BalancerV1BPool_patch.sol --disable-block-gas-limit -vv

interface IBPoolFull {
    function getFinalTokens() external view returns (address[] memory);
    function getBalance(address token) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function joinPool(uint256 poolAmountOut, uint256[] calldata maxAmountsIn) external;
    function exitPool(uint256 poolAmountIn, uint256[] calldata minAmountsOut) external;
    function swapExactAmountIn(
        address tokenIn,
        uint256 tokenAmountIn,
        address tokenOut,
        uint256 minAmountOut,
        uint256 maxPrice
    ) external returns (uint256 tokenAmountOut, uint256 spotPriceAfter);
    function joinswapExternAmountIn(address tokenIn, uint256 tokenAmountIn, uint256 minPoolAmountOut)
        external
        returns (uint256 poolAmountOut);
    function joinswapPoolAmountOut(address tokenIn, uint256 poolAmountOut, uint256 maxAmountIn)
        external
        returns (uint256 tokenAmountIn);
    function exitswapPoolAmountIn(address tokenOut, uint256 poolAmountIn, uint256 minAmountOut)
        external
        returns (uint256 tokenAmountOut);
}

contract BalancerV1BPoolPatchTest is Test {
    IBPoolFull internal constant POOL = IBPoolFull(0x2257aaac34BcB27900291f7B84eE2565A6cbaC57);
    address internal constant DPI = 0x1494CA1F11D487c2bBe4543E90080AeBa4BA3C2b;
    address internal constant USDC = 0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48;
    address internal constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address internal constant WBTC = 0x2260FAC5E5542a773Aa44fBCfeDf7C193bc2C599;

    uint256 internal constant SEED_WETH = 30_000_000 ether; // same working capital as the PoC
    uint256 internal constant SEED_WBTC = 100e8;
    string constant PATCHED_RUNTIME = "patch/runtime/0x2257aaac34bcb27900291f7b84ee2565a6cbac57.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25_872_273);
        vm.label(address(POOL), "BalancerV1BPool");
    }

    function _applyPatch() internal {
        vm.etch(address(POOL), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _reserves() internal view returns (uint256[4] memory r) {
        r[0] = POOL.getBalance(DPI);
        r[1] = POOL.getBalance(USDC);
        r[2] = POOL.getBalance(WETH);
        r[3] = POOL.getBalance(WBTC);
    }

    function _newAttacker() internal returns (BalancerV1BPoolAttack exploit) {
        exploit = new BalancerV1BPoolAttack();
        deal(WETH, address(exploit), SEED_WETH);
        deal(WBTC, address(exploit), SEED_WBTC);
    }

    /// Control: the original pool is drained (same attack, same fork block).
    /// The ~322-iteration join/exit loop needs ~107M gas, more than the fork block's 60M gas
    /// limit: run with --disable-block-gas-limit (see the command at the top).
    function test_vulnerable_exploitDrainsPool() public {
        uint256[4] memory r0 = _reserves();
        BalancerV1BPoolAttack exploit = _newAttacker();
        exploit.run();

        uint256 gotDpi = IERC20(DPI).balanceOf(address(exploit));
        uint256 gotUsdc = IERC20(USDC).balanceOf(address(exploit));
        uint256 gotWeth = IERC20(WETH).balanceOf(address(exploit)) - SEED_WETH;
        uint256 gotWbtc = IERC20(WBTC).balanceOf(address(exploit)) - SEED_WBTC;
        emit log_named_uint("vulnerable: 1-sat joins", exploit.joinCount());
        emit log_named_decimal_uint("vulnerable: DPI taken", gotDpi, 18);
        emit log_named_decimal_uint("vulnerable: USDC taken", gotUsdc, 6);
        emit log_named_decimal_uint("vulnerable: WETH taken", gotWeth, 18);
        emit log_named_decimal_uint("vulnerable: WBTC taken", gotWbtc, 8);

        assertGe(gotDpi, (r0[0] * 99) / 100, "DPI drained");
        assertGe(gotUsdc, (r0[1] * 99) / 100, "USDC drained");
        assertGe(gotWeth, (r0[2] * 99) / 100, "WETH drained");
        assertGe(gotWbtc, (r0[3] * 99) / 100, "WBTC drained");
    }

    /// The patched pool: the same attack reverts and every reserve stays in the pool.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[4] memory r0 = _reserves();
        uint256 supply0 = POOL.totalSupply();
        BalancerV1BPoolAttack exploit = _newAttacker();

        // No joinswapPoolAmountOut -> no BPT minted -> the final exitPool(0) has a zero ratio.
        vm.expectRevert(bytes("ERR_MATH_APPROX"));
        exploit.run();

        uint256[4] memory r1 = _reserves();
        emit log_named_decimal_uint("patched: pool DPI", r1[0], 18);
        emit log_named_decimal_uint("patched: pool USDC", r1[1], 6);
        emit log_named_decimal_uint("patched: pool WETH", r1[2], 18);
        emit log_named_decimal_uint("patched: pool WBTC", r1[3], 8);
        for (uint256 i = 0; i < 4; i++) {
            assertEq(r1[i], r0[i], "pool reserve unchanged");
        }
        assertEq(POOL.totalSupply(), supply0, "no BPT minted");
        assertEq(POOL.balanceOf(address(exploit)), 0, "attacker holds no BPT");
        assertEq(IERC20(DPI).balanceOf(address(exploit)), 0, "attacker got no DPI");
        assertEq(IERC20(USDC).balanceOf(address(exploit)), 0, "attacker got no USDC");
        assertEq(IERC20(WETH).balanceOf(address(exploit)), SEED_WETH, "attacker WETH = seed");
        assertEq(IERC20(WBTC).balanceOf(address(exploit)), SEED_WBTC, "attacker WBTC = seed");
    }

    /// The patched pool still serves LPs and traders: proportional join, proportional exit,
    /// swaps and the kept single-token join work; the two removed functions are gone.
    function test_patched_joinSwapExitStillWork() public {
        _applyPatch();
        address lp = makeAddr("lp");
        address[] memory tokens = POOL.getFinalTokens();
        assertEq(tokens.length, 4, "four bound tokens");

        uint256[] memory maxIn = new uint256[](4);
        uint256[] memory before = new uint256[](4);
        vm.startPrank(lp);
        for (uint256 i = 0; i < 4; i++) {
            maxIn[i] = POOL.getBalance(tokens[i]) / 50; // 2% of each reserve, enough for a 1% join
            deal(tokens[i], lp, maxIn[i]);
            IERC20(tokens[i]).approve(address(POOL), type(uint256).max);
            before[i] = maxIn[i];
        }

        // Proportional join: mint 1% of the supply.
        uint256 pao = POOL.totalSupply() / 100;
        POOL.joinPool(pao, maxIn);
        assertEq(POOL.balanceOf(lp), pao, "LP received the BPT it asked for");
        uint256[] memory paid = new uint256[](4);
        for (uint256 i = 0; i < 4; i++) {
            paid[i] = before[i] - IERC20(tokens[i]).balanceOf(lp);
            assertGt(paid[i], 0, "each token paid in");
        }

        // Proportional exit returns the LP's share (EXIT_FEE is 0; only wei-level rounding differs).
        uint256[] memory minOut = new uint256[](4);
        POOL.exitPool(pao, minOut);
        assertEq(POOL.balanceOf(lp), 0, "BPT burned");
        for (uint256 i = 0; i < 4; i++) {
            uint256 back = IERC20(tokens[i]).balanceOf(lp) - (before[i] - paid[i]);
            assertApproxEqRel(back, paid[i], 0.0001e18, "exit returns what was joined");
        }
        vm.stopPrank();

        // A trader swap still works.
        address trader = makeAddr("trader");
        deal(WETH, trader, 1 ether);
        vm.startPrank(trader);
        IERC20(WETH).approve(address(POOL), type(uint256).max);
        (uint256 usdcOut,) = POOL.swapExactAmountIn(WETH, 1 ether, USDC, 0, type(uint256).max);
        emit log_named_decimal_uint("patched: 1 WETH swapped for USDC", usdcOut, 6);
        assertGt(usdcOut, 1000e6, "swap pays a sane USDC amount");
        assertEq(IERC20(USDC).balanceOf(trader), usdcOut);

        // The kept single-token join (token amount in, BPT computed) still works.
        uint256 bptBefore = POOL.balanceOf(trader);
        deal(WETH, trader, 0.1 ether);
        uint256 bptOut = POOL.joinswapExternAmountIn(WETH, 0.1 ether, 0);
        emit log_named_decimal_uint("patched: BPT for 0.1 WETH via joinswapExternAmountIn", bptOut, 18);
        assertGt(bptOut, 0, "single-token join by token amount still mints");
        assertEq(POOL.balanceOf(trader), bptBefore + bptOut);

        // The two removed functions no longer exist.
        vm.expectRevert(bytes(""));
        POOL.joinswapPoolAmountOut(WBTC, pao, type(uint256).max);
        vm.expectRevert(bytes(""));
        POOL.exitswapPoolAmountIn(WBTC, 1, 0);
        vm.stopPrank();
    }
}

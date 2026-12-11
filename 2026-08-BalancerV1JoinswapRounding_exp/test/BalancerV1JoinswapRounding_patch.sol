// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import "./BalancerV1JoinswapRounding_exp.sol";

// Patch verification for the Balancer V1 BPool joinswapPoolAmountOut rounding drain (Aug 2026).
//
// The fix (patch/fix.diff): BMath.calcSingleInGivenPoolOut rounds the deposit it asks for UP
// (new BNum helpers bmulUp / bdivUp) instead of to nearest, and computes it as
// (tokenInRatio - 1) * balance rather than as the difference of two rounded balances. On a
// dust WBTC reserve the attacker's 1-satoshi joins now cost what they are worth, so
// joinswapPoolAmountOut(WBTC, poolOut, maxAmountIn = 1) reverts with ERR_LIMIT_IN.
//
// patch/runtime/<address>.hex is the patched source (patch/src/BMath.sol, patch/src/BNum.sol)
// compiled with the on-chain BPool's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-08-BalancerV1JoinswapRounding_exp --match-path test/BalancerV1JoinswapRounding_patch.sol -vv

interface IBPoolView {
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function getBalance(address token) external view returns (uint256);
    function getDenormalizedWeight(address token) external view returns (uint256);
    function getTotalDenormalizedWeight() external view returns (uint256);
    function getSwapFee() external view returns (uint256);
    function calcSingleInGivenPoolOut(uint256, uint256, uint256, uint256, uint256, uint256)
        external
        pure
        returns (uint256);
    function approve(address, uint256) external returns (bool);
}

/// Replays the attack schedule up to (not including) its first joinswapPoolAmountOut, so the
/// test can read the dust WBTC reserve the first 1-sat join is priced against.
contract CompressOnly {
    function run() external returns (uint256 firstPoolOut) {
        IERC20(USDC).approve(BPOOL, type(uint256).max);
        IERC20(WETH).approve(BPOOL, type(uint256).max);
        bytes memory raw = AttackSchedule.data();
        for (uint256 i = 0; i < AttackSchedule.N; i++) {
            uint256 o = i * 35;
            uint8 kind = uint8(raw[o]);
            uint256 amt;
            assembly {
                amt := mload(add(add(raw, 32), add(o, 3)))
            }
            if (kind == 1) return amt;
            require(kind == 0, "unexpected op before first join");
            address tin = uint8(raw[o + 1]) == 1 ? USDC : WETH;
            IBPool(BPOOL).swapExactAmountIn(tin, amt, WBTC, 0, type(uint256).max);
        }
        revert("no join");
    }
}

contract BalancerV1JoinswapRoundingPatchTest is Test {
    uint256 constant FORK_BLOCK = 25_872_273; // same block as test/BalancerV1JoinswapRounding_exp.sol
    string constant PATCHED_RUNTIME = "patch/runtime/0x2257aaac34bcb27900291f7b84ee2565a6cbac57.hex";
    IBPoolView constant P = IBPoolView(BPOOL);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(BPOOL, "Balancer V1 BPool");
    }

    function _applyPatch() internal {
        vm.etch(BPOOL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _poolBalances() internal view returns (uint256[4] memory b) {
        b[0] = P.getBalance(DPI);
        b[1] = P.getBalance(USDC);
        b[2] = P.getBalance(WETH);
        b[3] = P.getBalance(WBTC);
    }

    function _attack() internal returns (BalancerV1JoinswapRoundingExploit exp) {
        exp = new BalancerV1JoinswapRoundingExploit();
        // Flash-loan stand-in, exactly as in the PoC.
        deal(USDC, address(exp), USDC_DEBT);
        deal(WETH, address(exp), WETH_DEBT);
        deal(WBTC, address(exp), 100);
    }

    /// Control: on the original BPool the attack drains DPI / WETH / USDC.
    function test_vulnerable_exploitDrainsPool() public {
        uint256 dpiBefore = P.getBalance(DPI);
        BalancerV1JoinswapRoundingExploit exp = _attack();
        vm.prank(ATTACKER);
        exp.attack();

        uint256 dpiProfit = IERC20(DPI).balanceOf(ATTACKER);
        emit log_named_decimal_uint("vulnerable: attacker DPI", dpiProfit, 18);
        emit log_named_decimal_uint("vulnerable: attacker WETH", IERC20(WETH).balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: attacker USDC", IERC20(USDC).balanceOf(ATTACKER), 6);
        emit log_named_decimal_uint("vulnerable: pool DPI before", dpiBefore, 18);
        emit log_named_decimal_uint("vulnerable: pool DPI after", P.getBalance(DPI), 18);
        assertGt(dpiProfit, 400 ether, "DPI drained");
        assertGt(IERC20(WETH).balanceOf(ATTACKER), 5 ether, "WETH drained");
        assertGt(IERC20(USDC).balanceOf(ATTACKER), 10_000e6, "USDC drained");
    }

    /// The patched BPool: the same attack reverts on its first 1-sat join; nothing leaves the pool.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256[4] memory before = _poolBalances();
        uint256 supplyBefore = P.totalSupply();

        BalancerV1JoinswapRoundingExploit exp = _attack();
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("ERR_LIMIT_IN"));
        exp.attack();

        uint256[4] memory afterB = _poolBalances();
        for (uint256 i = 0; i < 4; i++) {
            assertEq(afterB[i], before[i], "pool reserve unchanged");
        }
        assertEq(P.totalSupply(), supplyBefore, "no BPT minted");
        assertEq(IERC20(DPI).balanceOf(ATTACKER), 0, "no DPI to attacker");
        assertEq(IERC20(WETH).balanceOf(ATTACKER), 0, "no WETH to attacker");
        assertEq(IERC20(USDC).balanceOf(ATTACKER), 0, "no USDC to attacker");
        assertEq(IERC20(WBTC).balanceOf(ATTACKER), 0, "no WBTC to attacker");
        emit log_named_decimal_uint("patched: pool DPI (unchanged)", afterB[0], 18);
        emit log_named_decimal_uint("patched: pool WETH (unchanged)", afterB[2], 18);
        emit log_named_decimal_uint("patched: pool USDC (unchanged)", afterB[1], 6);
    }

    /// On the dust reserve the attack creates, the patched math prices the first join honestly.
    function test_patched_dustJoinPricedHonestly() public {
        CompressOnly c = new CompressOnly();
        deal(USDC, address(c), USDC_DEBT);
        deal(WETH, address(c), WETH_DEBT);
        uint256 poolOut = c.run();

        uint256 bal = P.getBalance(WBTC);
        uint256 w = P.getDenormalizedWeight(WBTC);
        uint256 tw = P.getTotalDenormalizedWeight();
        uint256 supply = P.totalSupply();
        uint256 fee = P.getSwapFee();
        uint256 orig = P.calcSingleInGivenPoolOut(bal, w, supply, tw, poolOut, fee);
        _applyPatch();
        uint256 patched = P.calcSingleInGivenPoolOut(bal, w, supply, tw, poolOut, fee);

        emit log_named_uint("dust WBTC reserve (sats)", bal);
        emit log_named_decimal_uint("first join poolAmountOut (BPT)", poolOut, 18);
        emit log_named_decimal_uint("BPT supply", supply, 18);
        emit log_named_decimal_uint("WBTC weight", w, 18);
        emit log_named_decimal_uint("total weight", tw, 18);
        emit log_named_decimal_uint("swap fee", fee, 18);
        emit log_named_uint("original tokenAmountIn (sats)", orig);
        emit log_named_uint("patched tokenAmountIn (sats)", patched);
        assertEq(orig, 1, "original charges 1 sat");
        assertGt(patched, 1, "patched charges more than the attacker's maxAmountIn");
    }

    /// The patch keeps single-asset joins working: an honest WBTC join on the live pool costs
    /// what the original formula asks (rounded up by at most a couple of sats), mints the exact
    /// BPT requested, and the BPT can be exited again.
    function test_patched_honestJoinStillWorks() public {
        uint256 poolOut = P.totalSupply() / 1000; // 0.1% of the pool's BPT
        uint256 orig = P.calcSingleInGivenPoolOut(
            P.getBalance(WBTC), P.getDenormalizedWeight(WBTC), P.totalSupply(),
            P.getTotalDenormalizedWeight(), poolOut, P.getSwapFee()
        );
        _applyPatch();

        address lp = makeAddr("lp");
        deal(WBTC, lp, 1e8);
        uint256 wbtcBefore = P.getBalance(WBTC);
        vm.startPrank(lp);
        IERC20(WBTC).approve(BPOOL, type(uint256).max);
        uint256 paid = IBPool(BPOOL).joinswapPoolAmountOut(WBTC, poolOut, type(uint256).max);
        vm.stopPrank();

        emit log_named_uint("WBTC reserve (sats)", wbtcBefore);
        emit log_named_decimal_uint("poolAmountOut (BPT)", poolOut, 18);
        emit log_named_uint("original tokenAmountIn (sats)", orig);
        emit log_named_uint("patched tokenAmountIn (sats)", paid);
        assertGe(paid, orig, "never cheaper than before");
        assertLe(paid, orig + 2, "rounding up costs at most a couple of sats");
        assertEq(P.balanceOf(lp), poolOut, "exact BPT minted");
        assertEq(P.getBalance(WBTC), wbtcBefore + paid, "reserve credited");
        assertEq(IERC20(WBTC).balanceOf(lp), 1e8 - paid, "WBTC pulled");

        // Exit the BPT back to WBTC: the LP gets back slightly less than it paid (exit fee).
        vm.prank(lp);
        uint256 out = IBPool(BPOOL).exitswapPoolAmountIn(WBTC, poolOut, 0);
        emit log_named_uint("WBTC back on exit (sats)", out);
        assertGt(out, 0, "exit works");
        assertLe(out, paid, "no round-trip profit");
    }
}

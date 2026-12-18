// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

import "forge-std/Test.sol";
import "../patch/src/test/18431-protocols-invariants-can-be-broken-cyfrin-beanstalk-wells-ma.sol";

/// @notice Replays the Exploit's exact add/remove sequence against the PATCHED Well
///         (ConstantProduct2.calcReserve rounds up), checking the invariant
///         totalSupply() <= calcLpTokenSupply(reserves) after every step, then performs
///         the same final one-token withdrawal of 324542928 LP.
contract PatchedReplay {
    MockToken public token0;
    MockToken public token1;
    ConstantProduct2 public cp2;
    Well public well;

    uint256 public maxStepsChecked;
    uint256 public lpBeforeExit;

    constructor() {
        token0 = new MockToken();
        token1 = new MockToken();
        cp2 = new ConstantProduct2();
        well = new Well(IERC20(address(token0)), IERC20(address(token1)), IWellFunction(address(cp2)));
        token0.mint(address(this), type(uint128).max);
        token1.mint(address(this), type(uint128).max);
        token0.approve(address(well), type(uint256).max);
        token1.approve(address(well), type(uint256).max);
        _add(1_000e18, 1_000e18);
    }

    function _check() internal {
        uint256 calc = cp2.calcLpTokenSupply(well.getReserves(), "");
        require(well.totalSupply() <= calc, "invariant broken: totalSupply > calcLpTokenSupply");
        maxStepsChecked++;
    }

    function _add(uint256 a0, uint256 a1) internal {
        uint256[] memory amts = new uint256[](2);
        amts[0] = a0;
        amts[1] = a1;
        well.addLiquidity(amts, 0, address(this), type(uint256).max);
        _check();
    }

    function _removeLiq(uint256 lp) internal {
        uint256[] memory minOut = new uint256[](2);
        well.removeLiquidity(lp, minOut, address(this), type(uint256).max);
        _check();
    }

    function _removeOne(uint256 lp, uint256 idx) internal returns (uint256 out) {
        IERC20 t = idx == 0 ? IERC20(address(token0)) : IERC20(address(token1));
        out = well.removeLiquidityOneToken(lp, t, 0, address(this), type(uint256).max);
        _check();
    }

    /// Same calls, same numbers as Exploit.run(); returns the final withdrawal's output.
    function replay() external returns (uint256 finalOut, uint256 ts, uint256 calc) {
        _add(77_470_052_844_788_801_811_950_156_551, 17_435);
        _removeOne(5267, 0);
        _add(79_228_162_514_264_337_593_543_950_335, 0);
        _removeLiq(2_025_932_259_663_320_959_193_637_370_794);
        _add(69_069_904_726_099_247_337_000_262_288, 3);
        _removeLiq(122_797_404_990_851_137_316_041_024_188);
        _removeOne(1_690_276_116_468_540_706_301_000_000_000, 1);

        ts = well.totalSupply();
        calc = cp2.calcLpTokenSupply(well.getReserves(), "");

        // The withdrawal that reverted (arithmetic underflow) on the original code.
        lpBeforeExit = well.balanceOf(address(this));
        finalOut = _removeOne(324_542_928, 0);
    }
}

contract InvariantBreakPatchTest is Test {
    function test_patched_exploitBlocked() public {
        // 1. The same Exploit, compiled against the patched Well function: its own harm
        //    assertion fails because totalSupply() no longer drifts above calcLpTokenSupply.
        Exploit exploit = new Exploit();
        vm.expectRevert(bytes("totalSupply did not drift above calc supply"));
        exploit.run();

        // 2. Replay the same sequence without the Exploit's asserts: the invariant
        //    totalSupply() <= calcLpTokenSupply(reserves) holds after every step, and the
        //    final 324542928 LP one-token withdrawal succeeds instead of underflowing.
        PatchedReplay r = new PatchedReplay();
        (uint256 finalOut, uint256 ts, uint256 calc) = r.replay();

        assertLe(ts, calc, "patched: totalSupply must not exceed calcLpTokenSupply(reserves)");
        assertEq(r.maxStepsChecked(), 9, "invariant checked after the seed + 7 sequence steps + final exit");
        assertGt(finalOut, 0, "the 324542928 LP exit pays out token0");
        assertEq(
            r.well().balanceOf(address(r)), r.lpBeforeExit() - 324_542_928, "exactly the 324542928 LP were burned"
        );

        emit log_named_uint("patched totalSupply()          ", ts);
        emit log_named_uint("patched calcLpTokenSupply(res) ", calc);
        emit log_named_uint("patched slack (calc - ts)      ", calc - ts);
        emit log_named_uint("final 324542928 LP exit, token0", finalOut);
        emit log_named_uint("LP left after the exit         ", r.well().balanceOf(address(r)));
    }

    /// @dev Honest LP flow on a fresh patched Well: add, one-token exit, proportional exit.
    function test_patched_liquidityFlowsStillWork() public {
        MockToken t0 = new MockToken();
        MockToken t1 = new MockToken();
        ConstantProduct2 cp2 = new ConstantProduct2();
        Well well = new Well(IERC20(address(t0)), IERC20(address(t1)), IWellFunction(address(cp2)));

        t0.mint(address(this), 1_000e18);
        t1.mint(address(this), 1_000e18);
        t0.approve(address(well), type(uint256).max);
        t1.approve(address(well), type(uint256).max);
        uint256[] memory amts = new uint256[](2);
        amts[0] = 1_000e18;
        amts[1] = 1_000e18;
        uint256 lp = well.addLiquidity(amts, 0, address(this), type(uint256).max);
        assertEq(lp, 1e27, "1000/1000 seed mints 1e27 LP");

        // One-token exit of 1% of the LP: constant product gives 1000 - 1000*0.99^2 = 19.9 token0.
        uint256 out = well.removeLiquidityOneToken(1e25, IERC20(address(t0)), 0, address(this), type(uint256).max);
        assertEq(out, 19.9e18, "one-token exit pays the constant-product amount (rounded in the Well's favour)");
        assertLe(well.totalSupply(), cp2.calcLpTokenSupply(well.getReserves(), ""), "invariant after one-token exit");

        // Proportional exit of half the remaining LP.
        uint256 half = well.balanceOf(address(this)) / 2;
        uint256[] memory minOut = new uint256[](2);
        uint256[] memory outs = well.removeLiquidity(half, minOut, address(this), type(uint256).max);
        assertGt(outs[0], 0);
        assertGt(outs[1], 0);
        assertLe(well.totalSupply(), cp2.calcLpTokenSupply(well.getReserves(), ""), "invariant after proportional exit");

        // The rest can still leave through the one-token path.
        uint256 rest = well.balanceOf(address(this));
        uint256 out2 = well.removeLiquidityOneToken(rest, IERC20(address(t1)), 0, address(this), type(uint256).max);
        assertGt(out2, 0, "final one-token exit pays out");
        assertEq(well.totalSupply(), 0, "all LP burned");
        emit log_named_uint("one-token exit of 1e25 LP (token0)", out);
        emit log_named_uint("final one-token exit (token1)     ", out2);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Well.removeLiquidity asks the Well
// function for its outputs through IWellFunction.calcLPTokenUnderlying, the fix Beanstalk shipped
// in Basin commit 5271e9a, and the finding's QuadraticWell implements that function for its curve.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu.sol";

// Patch verification for finding 18433 (proportional removeLiquidity on a non-linear Well function).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/18433-removeliquidity-logic-is-not-correct-for-generalized-well-fu_exp.sol.
//
// Run offline: forge test --offline -vv
contract RemoveLiquidityPatchTest is Test {
    /// Same attack, patched Well: the first withdrawer no longer walks away with the honest LP's
    /// [0.25, 0.5], so the Exploit's own harm assertion fails and run() rolls back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockToken token0 = exploit.token0();
        MockToken token1 = exploit.token1();
        Well well = exploit.well();
        HonestLp victim = exploit.victim();

        vm.expectRevert(bytes("victim token1 out unexpected"));
        exploit.run();

        // Rolled back: the honest LP keeps its [1, 1], the attacker its [2, 1], the Well is empty.
        assertEq(token0.balanceOf(address(victim)), 1e18, "victim token0 intact");
        assertEq(token1.balanceOf(address(victim)), 1e18, "victim token1 intact");
        assertEq(token0.balanceOf(address(exploit)), 2e18, "attacker token0 unchanged");
        assertEq(token1.balanceOf(address(exploit)), 1e18, "attacker token1 unchanged (no +0.5 profit)");
        assertEq(well.totalSupply(), 0, "no LP outstanding");
    }

    /// The same four steps replayed without the Exploit's assertions: the Well invariant holds
    /// after every removal and the honest LP is paid exactly the same whether it exits first or
    /// last, so withdrawing first extracts nothing from it.
    function test_patched_firstWithdrawerGainsNothing() public {
        // Order 1 (the attack): first LP exits first, honest LP last.
        (uint256 hLast0, uint256 hLast1, uint256 a0, uint256 a1) = _replay(true);
        // Order 2: honest LP exits first.
        (uint256 hFirst0, uint256 hFirst1,,) = _replay(false);

        assertEq(hLast0, hFirst0, "honest LP token0 payout independent of exit order");
        assertEq(hLast1, hFirst1, "honest LP token1 payout independent of exit order");
        // Each LP token redeems 1 token0: honest 0.75e18 LP -> 0.75 token0, first LP 2.25e18 LP -> 2.25 token0.
        assertEq(hLast0, 0.75e18, "honest LP paid its LP amount in token0");
        assertEq(a0, 2.25e18, "first LP paid its LP amount in token0");
        // The first withdrawer ends with no token1 gain (the vulnerable run gave it +0.5).
        assertLe(a1, 1e18, "first LP gains no token1");
        emit log_named_uint("honest LP token0 out (exits last)", hLast0);
        emit log_named_uint("honest LP token1 out (exits last)", hLast1);
        emit log_named_uint("first LP token0 out", a0);
        emit log_named_uint("first LP token1 out", a1);
    }

    /// The Well still works: liquidity can be added and partly removed, the invariant holds,
    /// LP accounting is exact and the slippage check still applies to Well-function outputs.
    function test_patched_addRemoveKeepsInvariant() public {
        (MockToken t0, MockToken t1, QuadraticWell qwell, Well well) = _deploy();
        t0.mint(address(this), 10e18);
        t1.mint(address(this), 10e18);
        t0.approve(address(well), type(uint256).max);
        t1.approve(address(well), type(uint256).max);

        uint256[] memory amts = new uint256[](2);
        amts[0] = 1e18;
        amts[1] = 1e18;
        assertEq(well.addLiquidity(amts, 0, address(this)), 0.75e18, "LP minted by the Well function");

        uint256[] memory minOut = new uint256[](2);
        uint256[] memory out = well.removeLiquidity(0.375e18, minOut, address(this));
        assertEq(out[0], 0.375e18, "token0 out");
        assertEq(out[1], 0, "token1 out");
        assertEq(well.totalSupply(), 0.375e18, "LP burned");
        assertEq(qwell.wellInvariant(well.totalSupply(), well.getReserves()), 0, "invariant after remove");

        amts[0] = 0.5e18;
        amts[1] = 0.5e18;
        well.addLiquidity(amts, 0, address(this));
        assertEq(qwell.wellInvariant(well.totalSupply(), well.getReserves()), 0, "invariant after second add");

        // Slippage protection still applies to what the Well function pays out.
        minOut[1] = 1;
        uint256 lp = well.balanceOf(address(this));
        vm.expectRevert(abi.encodeWithSelector(Well.SlippageOut.selector, 0, 1));
        well.removeLiquidity(lp, minOut, address(this));

        minOut[1] = 0;
        out = well.removeLiquidity(lp, minOut, address(this));
        assertEq(out[0], lp, "full exit pays the LP amount in token0");
        assertEq(well.totalSupply(), 0, "all LP burned");
        assertEq(qwell.wellInvariant(0, well.getReserves()), 0, "invariant at zero supply");
    }

    function _deploy() internal returns (MockToken t0, MockToken t1, QuadraticWell qwell, Well well) {
        t0 = new MockToken();
        t1 = new MockToken();
        qwell = new QuadraticWell();
        well = new Well(IERC20(address(t0)), IERC20(address(t1)), IWellFunction(address(qwell)));
    }

    /// Fresh Well; honest LP adds [1,1], first LP adds [2,1] (the PoC's amounts), then both exit.
    function _replay(bool firstLpExitsFirst)
        internal
        returns (uint256 honest0, uint256 honest1, uint256 first0, uint256 first1)
    {
        (MockToken t0, MockToken t1, QuadraticWell qwell, Well well) = _deploy();
        HonestLp honest = new HonestLp(well, t0, t1);
        HonestLp firstLp = new HonestLp(well, t0, t1);
        t0.mint(address(honest), 1e18);
        t1.mint(address(honest), 1e18);
        t0.mint(address(firstLp), 2e18);
        t1.mint(address(firstLp), 1e18);

        honest.add(1e18, 1e18);
        firstLp.add(2e18, 1e18);
        assertEq(well.balanceOf(address(honest)), 0.75e18, "honest LP minted");
        assertEq(well.balanceOf(address(firstLp)), 2.25e18, "first LP minted");

        HonestLp a = firstLpExitsFirst ? firstLp : honest;
        HonestLp b = firstLpExitsFirst ? honest : firstLp;
        a.removeAll();
        assertEq(qwell.wellInvariant(well.totalSupply(), well.getReserves()), 0, "invariant after first exit");
        b.removeAll();
        assertEq(qwell.wellInvariant(well.totalSupply(), well.getReserves()), 0, "invariant after second exit");

        honest0 = t0.balanceOf(address(honest));
        honest1 = t1.balanceOf(address(honest));
        first0 = t0.balanceOf(address(firstLp));
        first1 = t1.balanceOf(address(firstLp));
    }
}

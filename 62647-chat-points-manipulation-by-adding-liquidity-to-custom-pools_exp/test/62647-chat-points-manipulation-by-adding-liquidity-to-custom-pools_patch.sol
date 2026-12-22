// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../patch/src/test/62647-chat-points-manipulation-by-adding-liquidity-to-custom-pools.sol";

/// Runs the PoC's own `Exploit` against the patched SVFHook (which now rejects pool keys
/// that are not the official WETH/SVF pool attached to this hook). The control is the
/// PoC's existing test, `ChatPointsTest.test_exploit`, on the original code.
contract ChatPointsPatchTest is Test {
    uint256 constant LIQ = 1000e18;

    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SVFHook hook = e.hook();
        MockERC20 weth = e.weth();
        MockERC20 svf = e.svf();

        uint256 wethBefore = weth.balanceOf(address(e));
        uint256 svfBefore = svf.balanceOf(address(e));

        vm.expectRevert(bytes("invalid hook"));
        e.run();

        // Harm did not happen: no chat points minted, no tokens moved.
        assertEq(hook.chatPoints(address(e)), 0, "no chat points for the attacker");
        assertEq(hook.totalPoints(), 0, "no points minted at all");
        assertEq(weth.balanceOf(address(e)), wethBefore, "attacker WETH unchanged");
        assertEq(svf.balanceOf(address(e)), svfBefore, "attacker SVF unchanged");
        assertEq(weth.balanceOf(address(hook)), 0, "hook received no WETH");
        emit log_named_uint("attacker chat points", hook.chatPoints(address(e)));
    }

    function test_patched_officialPoolStillAwardsPointsAtFullCost() public {
        MockERC20 weth = new MockERC20("WETH", "WETH");
        MockERC20 svf = new MockERC20("SVF", "SVF");
        SVFHook hook = new SVFHook(weth, svf);

        weth.mint(address(this), LIQ);
        svf.mint(address(this), LIQ);
        weth.approve(address(hook), type(uint256).max);
        svf.approve(address(hook), type(uint256).max);

        PoolKey memory key = PoolKey({
            currency0: address(weth), currency1: address(svf), fee: 3000, tickSpacing: 60, hooks: address(hook)
        });
        uint256 pts = hook.addLiquidity(key, LIQ, LIQ, LIQ);

        assertEq(pts, LIQ, "points for the liquidity added");
        assertEq(hook.chatPoints(address(this)), LIQ, "points credited");
        assertEq(hook.totalPoints(), LIQ, "total points");
        assertEq(weth.balanceOf(address(hook)), LIQ, "full WETH cost paid");
        assertEq(svf.balanceOf(address(hook)), LIQ, "full SVF cost paid");
        emit log_named_uint("honest LP chat points", pts);
        emit log_named_uint("honest LP WETH paid", weth.balanceOf(address(hook)));
    }

    function test_patched_rejectsWrongPairOnOfficialHook() public {
        MockERC20 weth = new MockERC20("WETH", "WETH");
        MockERC20 svf = new MockERC20("SVF", "SVF");
        MockERC20 other = new MockERC20("OTHER", "OTHER");
        SVFHook hook = new SVFHook(weth, svf);

        PoolKey memory key = PoolKey({
            currency0: address(weth), currency1: address(other), fee: 3000, tickSpacing: 60, hooks: address(hook)
        });
        vm.expectRevert(bytes("pair"));
        hook.addLiquidity(key, LIQ, type(uint256).max, type(uint256).max);
        assertEq(hook.totalPoints(), 0);
    }
}

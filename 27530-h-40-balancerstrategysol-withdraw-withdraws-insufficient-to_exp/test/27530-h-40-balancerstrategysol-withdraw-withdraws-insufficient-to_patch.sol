// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched BalancerStrategy: _withdraw passes amount - queued to the type-2
// exit. The vulnerable file's test is the control.
import "../patch/src/test/27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to.sol";

// Patch verification for finding 27530 (BalancerStrategy._withdraw scales a
// type-2 exact-tokens-out by pricePerShare).
// The control is test/27530-h-40-balancerstrategysol-withdraw-withdraws-insufficient-to_exp.sol.
//
// Run offline: forge test --offline -vv
contract BalancerStrategyPatchTest is Test {
    /// Same run, patched strategy: withdraw(1000 ether) succeeds, so the
    /// exploit's require that it reverted fails and the exit is rolled back.
    /// Calling withdraw directly afterwards credits the full 1000 WETH.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        BalancerStrategy strategy = exp.strategy();
        MockPool pool = exp.pool();
        MockERC20 weth = exp.weth();

        assertEq(pool.balanceOf(address(strategy)), 10_000 ether, "seeded bpt");
        assertEq(weth.balanceOf(address(strategy)), 0, "no idle weth");
        assertEq(strategy.queued(), 0, "queued");
        assertEq(pool.getRate(), 2e18, "rate");

        vm.expectRevert(bytes("harm: withdraw must revert (insufficient)"));
        exp.run();

        assertEq(pool.balanceOf(address(strategy)), 10_000 ether, "bpt rolled back");
        assertEq(weth.balanceOf(address(strategy)), 0, "weth rolled back");
        assertFalse(exp.withdrawReverted(), "flag not stored");

        strategy.withdraw(exp.WANT());
        assertEq(weth.balanceOf(address(strategy)), 1000 ether, "full weth, not 500");
        assertEq(pool.balanceOf(address(strategy)), 9_000 ether, "1000 bpt burned");
        assertEq(strategy.queued(), 0, "queued cleared");
        console2.log("patched withdraw WETH");
        console2.log(weth.balanceOf(address(strategy)));
    }

    /// An honest withdraw pays the requested WETH whether or not getRate is 1.
    /// Idle WETH covers a request without exiting; a shortfall exits for exactly
    /// the deficit. The reduction leaves the WETH on the strategy (the YieldBox
    /// transfer is omitted in the original file).
    function test_patched_withdrawPaysRequestedWeth() public {
        // rate 2e18 used to size the exit at half the deficit; 4e18 at a quarter.
        // rate 1e18 cancelled in the old multiply-and-divide, and still pays 1000.
        _assertFullExit(2e18);
        _assertFullExit(4e18);
        _assertFullExit(1e18);
        _assertIdleCovers();
        _assertPartialBuffer();
    }

    function _assertFullExit(uint256 rate) internal {
        (BalancerStrategy s, MockERC20 weth, MockPool pool) = _deploy(rate, 10_000 ether, 0);
        s.withdraw(1000 ether);
        assertEq(weth.balanceOf(address(s)), 1000 ether, "full 1000 weth");
        assertEq(pool.balanceOf(address(s)), 9_000 ether, "burned 1000 bpt");
        assertEq(s.queued(), 0, "queued");
        console2.log("patched full exit at rate");
        console2.log(rate);
        console2.log(weth.balanceOf(address(s)));
    }

    function _assertIdleCovers() internal {
        (BalancerStrategy s, MockERC20 weth, MockPool pool) = _deploy(2e18, 10_000 ether, 400 ether);
        s.withdraw(400 ether);
        assertEq(weth.balanceOf(address(s)), 400 ether, "idle weth stays");
        assertEq(pool.balanceOf(address(s)), 10_000 ether, "no bpt burned");
        assertEq(s.queued(), 0, "queued spent");
    }

    function _assertPartialBuffer() internal {
        // 200 idle plus an 800 deficit. The vault pays 800, and the balance check sees 1000.
        (BalancerStrategy s, MockERC20 weth, MockPool pool) = _deploy(2e18, 10_000 ether, 200 ether);
        s.withdraw(1000 ether);
        assertEq(weth.balanceOf(address(s)), 1000 ether, "200 idle + 800 from pool");
        assertEq(pool.balanceOf(address(s)), 9_200 ether, "burned the 800 deficit");
        assertEq(s.queued(), 0, "queued cleared");
    }

    function _deploy(uint256 rate, uint256 bpt, uint256 idle)
        internal
        returns (BalancerStrategy strategy, MockERC20 weth, MockPool pool)
    {
        weth = new MockERC20("WETH", "WETH", 18);
        pool = new MockPool(rate);
        MockBalancerVault vault = new MockBalancerVault(weth, pool);
        strategy = new BalancerStrategy(weth, pool, vault);
        strategy.seed(bpt, idle);
    }
}

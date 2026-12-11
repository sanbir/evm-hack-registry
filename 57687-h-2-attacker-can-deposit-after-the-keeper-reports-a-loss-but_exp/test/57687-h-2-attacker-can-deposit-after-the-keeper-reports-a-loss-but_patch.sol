// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Strategy.harvestAndReport()
// counts the BOLD value of collateral still awaiting auction, so report() no longer books
// a temporary loss between a Stability Pool liquidation and the collateral sale.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/57687-h-2-attacker-can-deposit-after-the-keeper-reports-a-loss-but.sol";

// Patch verification for finding 57687 (Yearn yBOLD H-2: deposit after a loss report
// free-rides the collateral recovery). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/57687-h-2-attacker-can-deposit-after-the-keeper-reports-a-loss-but_exp.sol.
//
// Run offline: forge test --offline -vv
contract YBoldLossReportPatchTest is Test {
    /// Same attack, patched Strategy. The exploit's own check that a 50e18 loss was booked
    /// fails, and a manual replay of every step shows nobody gains or loses anything.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 bold = exploit.asset();
        Strategy strategy = exploit.strategy();
        address victim = address(exploit.victim());
        address attacker = address(exploit.attacker());

        vm.expectRevert(bytes("loss booked"));
        exploit.run();

        // The whole run is rolled back: both actors still hold their 100 BOLD.
        assertEq(bold.balanceOf(victim), 100e18, "victim untouched");
        assertEq(bold.balanceOf(attacker), 100e18, "attacker untouched");
        assertEq(strategy.totalSupply(), 0, "no shares minted");

        // Replay the same steps without the exploit's assertions.
        Actor v = exploit.victim();
        Actor a = exploit.attacker();
        v.doDeposit(100e18); // 1. victim deposits
        strategy.simulateLiquidation(50e18, 50e18); // 2. -50 BOLD, +50 coll pending
        (uint256 p1, uint256 loss1) = strategy.report(); // 3. keeper report
        assertEq(loss1, 0, "no temporary loss booked");
        assertEq(p1, 0, "no profit either");
        assertEq(strategy.totalAssets(), 100e18, "PPS stays 1.0");

        a.doDeposit(100e18); // 4. attacker deposits
        assertEq(strategy.balanceOf(attacker), 100e18, "attacker mints at fair PPS");

        strategy.tend(); // 5. coll sold for 50 BOLD
        (uint256 p2, uint256 loss2) = strategy.report();
        assertEq(p2, 0, "sale realizes what was already counted");
        assertEq(loss2, 0);
        assertEq(strategy.totalAssets(), 200e18);

        a.doRedeemAll(); // 6. both redeem
        v.doRedeemAll();
        assertEq(bold.balanceOf(attacker), 100e18, "attacker profit 0");
        assertEq(bold.balanceOf(victim), 100e18, "victim loss 0");
    }

    /// A real loss (collateral worth less than the BOLD burned) is still reported, and the
    /// health check still rejects it when enabled.
    function test_patched_realLossStillReported() public {
        (MockERC20 bold, Strategy strategy, Actor user) = _fresh();
        user.doDeposit(100e18);

        strategy.simulateLiquidation(50e18, 40e18); // 10 BOLD of real loss
        vm.expectRevert(bytes("health check"));
        strategy.report();

        strategy.setDoHealthCheck(false);
        (uint256 profit, uint256 loss) = strategy.report();
        assertEq(profit, 0);
        assertEq(loss, 10e18, "only the real loss is booked");
        assertEq(strategy.totalAssets(), 90e18);

        strategy.tend();
        (profit, loss) = strategy.report();
        assertEq(profit, 0);
        assertEq(loss, 0);

        user.doRedeemAll();
        assertEq(bold.balanceOf(address(user)), 90e18, "user bears exactly the real loss");
    }

    /// Ordinary deposits, yield and redemptions work with the health check on.
    function test_patched_depositsProfitAndRedeemsWork() public {
        (MockERC20 bold, Strategy strategy, Actor user) = _fresh();
        Actor second = new Actor(strategy, bold);
        bold.mint(address(second), 50e18);

        user.doDeposit(100e18);
        bold.mint(address(strategy), 10e18); // 10 BOLD of yield
        (uint256 profit, uint256 loss) = strategy.report();
        assertEq(profit, 10e18);
        assertEq(loss, 0);

        second.doDeposit(50e18); // 50 BOLD at PPS 1.1
        assertEq(strategy.balanceOf(address(second)), uint256(50e18) * 100e18 / 110e18);

        user.doRedeemAll();
        assertEq(bold.balanceOf(address(user)), 110e18, "user gets deposit + yield");
        second.doRedeemAll();
        assertApproxEqAbs(bold.balanceOf(address(second)), 50e18, 1, "second gets its deposit back");
    }

    function _fresh() internal returns (MockERC20 bold, Strategy strategy, Actor user) {
        bold = new MockERC20();
        strategy = new Strategy(bold);
        user = new Actor(strategy, bold);
        bold.mint(address(user), 100e18);
    }
}

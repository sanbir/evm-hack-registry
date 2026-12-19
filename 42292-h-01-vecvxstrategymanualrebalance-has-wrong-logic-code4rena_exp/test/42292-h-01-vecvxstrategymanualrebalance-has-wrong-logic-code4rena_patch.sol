// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VeStrategy.manualRebalance
// computes newLockAmount and subtracts balanceInLock, as Badger shipped in vested-cvx
// MyStrategy. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/42292-h-01-vecvxstrategymanualrebalance-has-wrong-logic-code4rena.sol";

// Patch verification for finding 42292 (manualRebalance subtracts a 1e18 ratio from a CVX amount).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42292-h-01-vecvxstrategymanualrebalance-has-wrong-logic-code4rena_exp.sol.
//
// Run offline: cd 42292-h-01-vecvxstrategymanualrebalance-has-wrong-logic-code4rena_exp && forge test --offline -vv
contract Finding42292PatchTest is Test {
    /// Same Exploit, patched strategy: lastCvxToLock is the 100 CVX shortfall, so the
    /// run's require of the buggy 899.2 gap reverts and the setup balances stay put.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Cvx cvx = e.cvx();
        Locker locker = e.locker();
        VeStrategy strat = e.strat();

        vm.expectRevert(bytes("ratio gap"));
        e.run();

        assertEq(cvx.balanceOf(address(locker)), 800 ether, "locker token");
        assertEq(cvx.balanceOf(address(strat)), 200 ether, "liquid");
        assertEq(locker.balanceOf(address(strat)), 800 ether, "locked");
        assertEq(strat.lastLocked(), 0, "no lock recorded");

        console2.log("locker after blocked run", cvx.balanceOf(address(locker)));
        console2.log("liquid after blocked run", cvx.balanceOf(address(strat)));
    }

    /// Governance can still rebalance: 90 percent of 1000 locks the 100 shortfall
    /// and leaves 100 liquid. A second call at the same target is a no-op.
    function test_patched_rebalanceLocksOnlyTheShortfall() public {
        Cvx cvx = new Cvx();
        Locker locker = new Locker(cvx);
        VeStrategy strat = new VeStrategy(cvx, locker);
        cvx.mint(address(locker), 800 ether);
        locker.sync(address(strat), 800 ether);
        cvx.mint(address(strat), 200 ether);

        strat.manualRebalance(9000);
        assertEq(strat.lastCvxToLock(), 100 ether, "shortfall");
        assertEq(strat.lastLocked(), 100 ether, "locked this call");
        assertEq(locker.balanceOf(address(strat)), 900 ether, "90 percent locked");
        assertEq(cvx.balanceOf(address(strat)), 100 ether, "100 stays liquid");
        assertEq(cvx.balanceOf(address(locker)), 900 ether, "locker token");

        strat.manualRebalance(9000);
        assertEq(locker.balanceOf(address(strat)), 900 ether, "already at target");
        assertEq(cvx.balanceOf(address(strat)), 100 ether, "liquid unchanged");

        console2.log("patched liquid left", cvx.balanceOf(address(strat)));
        console2.log("patched locked", locker.balanceOf(address(strat)));
    }
}

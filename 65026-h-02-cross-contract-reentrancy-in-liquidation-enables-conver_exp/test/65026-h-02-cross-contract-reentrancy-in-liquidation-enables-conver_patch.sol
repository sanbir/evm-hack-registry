// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PanopticPool._liquidate holds a
// pool-wide reentrancy lock until both collateral trackers are settled, and
// CollateralTracker.transfer/transferFrom revert while that lock is held (Panoptic's
// mitigation: the pool's numberOfLegs() view reverts on reentry). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver.sol";

// Patch verification for finding 65026 (Panoptic H-02, cross-contract reentrancy in liquidation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65026-h-02-cross-contract-reentrancy-in-liquidation-enables-conver_exp.sol.
//
// Run offline: forge test --offline -vv
contract PhantomShareReentrancyPatchTest is Test {
    /// Same attack, patched contracts: the reentrant ct1.transferFrom inside the ETH refund
    /// reverts, the refund fails and the whole liquidation is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), 1 wei);
        MockERC20 token1 = e.token1();
        CollateralTracker ct1 = e.ct1();
        address liq = address(e.liquidator());

        vm.expectRevert(bytes("eth"));
        e.run();

        // The vault keeps every asset; the liquidator holds no ct1 shares and no token1.
        assertEq(token1.balanceOf(address(ct1)), 1000e18, "vault intact");
        assertEq(token1.balanceOf(liq), 0, "attacker got no assets");
        assertEq(ct1.balanceOf(liq), 0, "attacker got no shares");
        assertEq(ct1._internalSupply(), 1000e18, "no phantom minted into supply");
        assertEq(ct1.totalSupply(), 1000e18, "totalSupply unchanged");
        assertEq(e.stolen(), 0, "nothing stolen");
    }

    /// An honest liquidation still settles: the ETH refund reaches a liquidator that does not
    /// re-enter, both trackers revoke the full phantom, the lock is released, and ordinary
    /// share transfers and redemptions work afterwards.
    function test_patched_honestLiquidationAndTransfersStillWork() public {
        MockERC20 t0 = new MockERC20();
        MockERC20 t1 = new MockERC20();
        PanopticPoolView v = new PanopticPoolView();
        CollateralTracker c0 = new CollateralTracker(t0, v);
        CollateralTracker c1 = new CollateralTracker(t1, v);
        PanopticPool pool = new PanopticPool(c0, c1, v);
        c0.setPoolOnly(address(pool));
        c1.setPoolOnly(address(pool));

        address lp = address(0xA11);
        address bob = address(0xB0B);
        address victim = address(0xD00D);
        address liquidator = address(0xBEEF); // EOA: accepts the refund, no callback

        t1.mint(address(this), 1000e18);
        c1.deposit(lp, 1000e18);
        v.setLegs(victim, 1);

        vm.deal(address(this), 1 wei);
        pool._liquidate{value: 1 wei}(victim, liquidator);

        assertEq(liquidator.balance, 1 wei, "refund delivered");
        assertEq(c0.balanceOf(victim), 0, "ct0 phantom revoked");
        assertEq(c1.balanceOf(victim), 0, "ct1 phantom revoked");
        assertEq(c1._internalSupply(), 1000e18, "supply unchanged");
        assertFalse(pool.reentrancyGuardEntered(), "lock released");

        // Outside a liquidation the trackers' share transfers work as before.
        vm.prank(lp);
        c1.transfer(bob, 400e18);
        vm.prank(lp);
        c1.approve(address(this), 100e18);
        c1.transferFrom(lp, bob, 100e18);
        assertEq(c1.balanceOf(lp), 500e18, "lp shares");
        assertEq(c1.balanceOf(bob), 500e18, "bob shares");

        vm.prank(bob);
        assertEq(c1.redeem(500e18, bob), 500e18, "bob redeems");
        assertEq(t1.balanceOf(bob), 500e18, "bob assets");
        assertEq(t1.balanceOf(address(c1)), 500e18, "vault holds lp's half");

        // Accounts with open legs are still blocked, as before.
        v.setLegs(lp, 1);
        vm.prank(lp);
        vm.expectRevert(bytes("PositionCountNotZero"));
        c1.transfer(bob, 1);
    }
}

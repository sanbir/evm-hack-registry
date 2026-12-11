// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter.claimLend keeps
// grantLendInternal's return value (the un-granted remainder, 0 on a successful grant) and
// writes it back with lendStorage.updateLendAccrued, the mitigation of Sherlock issue #148.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/58370-lend-repeated-claims-of-the-same-rewards-drain-lend-reserves.sol";

// Patch verification for finding 58370 (Lend H-1: repeated claims of the same LEND reward).
// The control (the drain succeeds on the original code) is the PoC's own test,
// test/58370-lend-repeated-claims-of-the-same-rewards-drain-lend-reserves_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58370PatchTest is Test {
    /// Same run, patched router: the first claim pays the 100e18 and resets lendAccrued to 0,
    /// so the five repeat claims pay nothing and the exploit's own check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendToken lend = e.lend();
        CoreRouter router = e.vuln();
        LendStorage store = e.lendStorage();
        assertEq(lend.balanceOf(address(router)), 1000e18, "setup: router reserve");

        vm.expectRevert(bytes("did not re-claim the same reward"));
        e.run();

        // The run was rolled back: the reserve is intact and the attacker holds nothing.
        assertEq(lend.balanceOf(address(router)), 1000e18, "reserve intact");
        assertEq(lend.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.profit(), 0, "no profit recorded");

        // The same sequence outside the reverting check: accrue 100e18 once, claim 6 times.
        store.setAccrued(address(this), 100e18);
        address[] memory holders = new address[](1);
        holders[0] = address(this);
        LToken[] memory noMarkets = new LToken[](0);
        for (uint256 k = 0; k < 6; k++) {
            router.claimLend(holders, noMarkets, false, false);
        }
        assertEq(lend.balanceOf(address(this)), 100e18, "paid exactly once");
        assertEq(store.lendAccrued(address(this)), 0, "accrued reset");
        assertEq(lend.balanceOf(address(router)), 900e18, "reserve lost only the 100e18 owed");
        emit log_named_uint("received after 6 claims", lend.balanceOf(address(this)));
        emit log_named_uint("router reserve left", lend.balanceOf(address(router)));
    }

    /// Honest users still get paid: each holder receives exactly their accrual, new accrual
    /// is claimable later, and a grant the reserve cannot cover stays owed until it can.
    function test_patched_claimPaysAccruedOnceAndKeepsUnpaid() public {
        LendToken lend = new LendToken();
        Lendtroller troller = new Lendtroller(address(lend));
        LendStorage store = new LendStorage();
        CoreRouter router = new CoreRouter(troller, store);
        lend.mint(address(router), 1000e18);

        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        store.setAccrued(alice, 100e18);
        store.setAccrued(bob, 250e18);

        address[] memory holders = new address[](2);
        holders[0] = alice;
        holders[1] = bob;
        LToken[] memory noMarkets = new LToken[](0);

        router.claimLend(holders, noMarkets, false, false);
        assertEq(lend.balanceOf(alice), 100e18, "alice paid");
        assertEq(lend.balanceOf(bob), 250e18, "bob paid");
        assertEq(store.lendAccrued(alice), 0, "alice reset");
        assertEq(store.lendAccrued(bob), 0, "bob reset");

        // A second claim with nothing new accrued pays nothing.
        router.claimLend(holders, noMarkets, false, false);
        assertEq(lend.balanceOf(alice), 100e18, "alice not paid twice");
        assertEq(lend.balanceOf(bob), 250e18, "bob not paid twice");
        assertEq(lend.balanceOf(address(router)), 650e18, "reserve minus what was owed");

        // New accrual is paid on the next claim.
        store.setAccrued(alice, 40e18);
        router.claimLend(holders, noMarkets, false, false);
        assertEq(lend.balanceOf(alice), 140e18, "new accrual paid");
        assertEq(store.lendAccrued(alice), 0, "reset again");

        // More accrued than the reserve holds: nothing is paid and the debt is kept (the
        // remainder is written back), then paid in full once the reserve is refilled.
        store.setAccrued(bob, 1000e18);
        router.claimLend(holders, noMarkets, false, false);
        assertEq(lend.balanceOf(bob), 250e18, "not paid while reserve is short");
        assertEq(store.lendAccrued(bob), 1000e18, "unpaid accrual kept");
        lend.mint(address(router), 1000e18);
        router.claimLend(holders, noMarkets, false, false);
        assertEq(lend.balanceOf(bob), 1250e18, "paid once refilled");
        assertEq(store.lendAccrued(bob), 0, "reset after payment");
    }
}

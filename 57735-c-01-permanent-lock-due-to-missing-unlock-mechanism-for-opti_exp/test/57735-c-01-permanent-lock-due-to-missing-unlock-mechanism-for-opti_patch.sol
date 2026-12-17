// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool records each writer's
// call collateral, exerciseOrLiquidate settles a worthless (at maturity) or expired
// option by unlocking that collateral and returning it, a profitable exercise releases only
// that writer's collateral through _unlockLiquidity, and _unlockLiquidity is the counterpart
// of _lockLiquidity. Asset is byte-for-byte the vulnerable file. Exploit's stuck-funds
// check is if (released != 0) revert("withdraw succeeded"), the same reason, so the
// playground can point at the reverting line under viaIR.
import {Exploit, Asset, Pool} from "../patch/src/test/57735-c-01-permanent-lock-due-to-missing-unlock-mechanism-for-opti.sol";

// Patch verification for finding 57735 (Hyperhyper C-01, lock without unlock).
// The control (1000 tokens stay locked on the original code) is the PoC's own test,
// test/57735-c-01-permanent-lock-due-to-missing-unlock-mechanism-for-opti_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57735PatchTest is Test {
    uint256 internal constant N = 1000 ether;

    /// Same run, patched pool: the worthless option's exit now releases the 1000, so the
    /// exploit's check that nothing was released fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        Pool pool = e.pool();

        vm.expectRevert(bytes("withdraw succeeded"));
        e.run();

        // Rolled back: nothing is locked and nothing sits in the pool.
        assertEq(pool.lockedToken(), 0, "nothing locked");
        assertEq(token.balanceOf(address(pool)), 0, "pool holds nothing");

        // The same steps as run(), from a depositor that does not insist on the lock:
        // open a 1000 call, see it is not exercisable, take the only exit.
        token.mint(address(this), N);
        token.approve(address(pool), N);
        pool.openCall(N);
        assertEq(pool.lockedToken(), N, "1000 locked on open");
        assertEq(pool.isPayoffAvailable(0), false, "worthless option is still not exercisable");
        uint256 released = pool.exerciseOrLiquidate(0);
        assertEq(released, N, "settle releases the 1000");
        assertEq(pool.lockedToken(), 0, "lock removed");
        assertEq(pool.lockedTokenOf(address(this)), 0, "writer's lock removed");
        assertEq(token.balanceOf(address(pool)), 0, "nothing stuck in the pool");
        assertEq(token.balanceOf(address(this)), N, "depositor has its 1000 back");
        console2.log("released after settle", released);
    }

    /// Settling unlocks only the caller's own collateral; other writers stay locked
    /// until they settle themselves, and lockedToken tracks the remainder exactly.
    function test_patched_settleReturnsOnlyOwnCollateral() public {
        Asset token = new Asset();
        Pool pool = new Pool(token);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        _open(token, pool, alice, 1000 ether);
        _open(token, pool, bob, 500 ether);
        assertEq(pool.lockedToken(), 1500 ether, "both locked");

        vm.prank(alice);
        assertEq(pool.exerciseOrLiquidate(0), 1000 ether, "alice gets her 1000");
        assertEq(token.balanceOf(alice), 1000 ether, "alice balance");
        assertEq(pool.lockedToken(), 500 ether, "bob's 500 still locked");
        assertEq(token.balanceOf(address(pool)), 500 ether, "pool holds bob's 500");

        // A second settle by alice has nothing left to release.
        vm.prank(alice);
        assertEq(pool.exerciseOrLiquidate(0), 0, "nothing more for alice");

        vm.prank(bob);
        assertEq(pool.exerciseOrLiquidate(0), 500 ether, "bob gets his 500");
        assertEq(pool.lockedToken(), 0, "all unlocked");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");
    }

    /// A profitable option missed its window: it is no longer exercisable, but it is
    /// settled and the collateral comes back instead of being locked forever.
    function test_patched_expiredOptionIsSettled() public {
        Asset token = new Asset();
        Pool pool = new Pool(token);
        _open(token, pool, address(this), N);

        vm.warp(pool.maturity() + pool.exerciseWindow() + 1);
        assertEq(pool.isPayoffAvailable(5 ether), false, "window missed");
        assertEq(pool.exerciseOrLiquidate(5 ether), N, "expired option settles");
        assertEq(token.balanceOf(address(this)), N, "collateral back");
        assertEq(pool.lockedToken(), 0, "unlocked");
    }

    /// Before maturity nothing is released. A single writer's profitable exercise inside
    /// the window still returns that writer's own collateral.
    function test_patched_exerciseAndPreMaturityUnchanged() public {
        Asset token = new Asset();
        Pool pool = new Pool(token);
        _open(token, pool, address(this), N);

        vm.warp(0); // before maturity (1)
        assertEq(pool.exerciseOrLiquidate(0), 0, "no settle before maturity");
        assertEq(pool.lockedToken(), N, "still locked before maturity");

        vm.warp(pool.maturity() + 1 days);
        assertEq(pool.isPayoffAvailable(5 ether), true, "profitable in window");
        assertEq(pool.exerciseOrLiquidate(5 ether), N, "exercise releases the lock");
        assertEq(pool.lockedToken(), 0, "lock cleared by exercise");
        assertEq(pool.lockedTokenOf(address(this)), 0, "writer's lock record cleared by exercise");
        assertEq(token.balanceOf(address(this)), N, "holder paid");
    }

    /// A profitable exercise inside the window pays only the exercising writer's collateral.
    /// The other writer's lock stays, and that writer can still settle afterwards.
    function test_patched_exercisePaysOnlyOwnCollateral() public {
        Asset token = new Asset();
        Pool pool = new Pool(token);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        _open(token, pool, alice, 1000 ether);
        _open(token, pool, bob, 500 ether);
        assertEq(pool.lockedToken(), 1500 ether, "both locked");

        vm.warp(pool.maturity() + 1 days);
        vm.prank(alice);
        assertEq(pool.exerciseOrLiquidate(5 ether), 1000 ether, "alice exercises only her 1000");
        assertEq(token.balanceOf(alice), 1000 ether, "alice paid her collateral");
        assertEq(pool.lockedTokenOf(alice), 0, "alice's record cleared");
        assertEq(pool.lockedToken(), 500 ether, "bob's 500 still locked");
        assertEq(pool.lockedTokenOf(bob), 500 ether, "bob's record intact");
        assertEq(token.balanceOf(address(pool)), 500 ether, "pool holds bob's 500");

        vm.prank(bob);
        assertEq(pool.exerciseOrLiquidate(0), 500 ether, "bob settles his 500");
        assertEq(pool.lockedToken(), 0, "all unlocked");
        assertEq(pool.lockedTokenOf(bob), 0, "bob's record cleared");
        assertEq(token.balanceOf(bob), 500 ether, "bob paid");
        assertEq(token.balanceOf(address(pool)), 0, "pool empty");
    }

    function _open(Asset token, Pool pool, address who, uint256 amount) internal {
        token.mint(who, amount);
        vm.startPrank(who);
        token.approve(address(pool), amount);
        pool.openCall(amount);
        vm.stopPrank();
    }
}

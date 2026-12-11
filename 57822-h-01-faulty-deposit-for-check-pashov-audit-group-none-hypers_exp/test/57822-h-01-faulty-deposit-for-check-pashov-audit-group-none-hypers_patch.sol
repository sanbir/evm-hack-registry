// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VePeg.deposit_for accepts a
// perpetual lock (`end > block.timestamp || perpetuallyLocked`), as the Pashov Audit Group
// recommendation asks. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/57822-h-01-faulty-deposit-for-check-pashov-audit-group-none-hypers.sol";

// Patch verification for finding 57822 (deposit_for rejects a perpetual lock).
// The control (the claim reverts on the original code) is the PoC's own test,
// test/57822-h-01-faulty-deposit-for-check-pashov-audit-group-none-hypers_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57822PatchTest is Test {
    /// Same run, patched ve: the claim goes through, so the run's check that it reverted
    /// fails and the run rolls back. Replaying the same claim on the same contracts then
    /// credits the perpetual lock with the 100 reward and empties the distributor.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Reward token = e.token();
        VePeg ve = e.ve();
        Distributor dist = e.dist();
        assertFalse(ve.allowPerpetual(), "same ve config as the vulnerable run");

        vm.expectRevert(bytes("claim reverts"));
        e.run();

        // The same claim, on the same perpetual lock (id 1, end 0, 10 locked).
        (uint256 amount0, uint256 end0, bool perpetual0) = ve.locked(1);
        assertEq(amount0, 10 ether, "lock holds 10");
        assertEq(end0, 0, "perpetual lock stores end = 0");
        assertTrue(perpetual0, "perpetual");

        token.mint(address(this), 100 ether);
        token.approve(address(dist), 100 ether);
        dist.fund(1, 100 ether);
        uint256 paid = dist.claim(1);

        (uint256 amount1,,) = ve.locked(1);
        assertEq(paid, 100 ether, "claim returns 100");
        assertEq(amount1, 110 ether, "the lock is credited the 100 reward");
        assertEq(ve.perpetuallyLockedBalance(), 100 ether, "perpetual balance grows by 100");
        assertEq(dist.pending(1), 0, "nothing left pending");
        assertEq(token.balanceOf(address(dist)), 0, "nothing stuck in the distributor");
        assertEq(token.balanceOf(address(ve)), 100 ether, "ve holds the 100");
        console2.log("patched lock amount after claim");
        console2.log(amount1);
    }

    /// The patched deposit_for still serves ordinary locks: a live timed lock is credited,
    /// and an expired timed lock is still rejected (the claim pays the owner instead).
    function test_patched_timedLocksUnchanged() public {
        Reward token = new Reward();
        VePeg ve = new VePeg(token, false);
        Distributor dist = new Distributor(token, ve);
        token.mint(address(this), 200 ether);
        token.approve(address(ve), type(uint256).max);
        token.approve(address(dist), type(uint256).max);

        // Lock 2: a timed lock that is still live. Lock 3: a timed lock that has expired.
        // VePeg exposes no timed-lock constructor, so set the struct slots directly:
        // locked is the mapping at slot 1 (token at slot 0); the struct is amount, end, perpetuallyLocked.
        vm.warp(1_000_000);
        _setLock(address(ve), 2, 10 ether, block.timestamp + 1 weeks);
        _setLock(address(ve), 3, 10 ether, block.timestamp - 1);
        vm.store(address(ve), keccak256(abi.encode(uint256(3), uint256(2))), bytes32(uint256(uint160(address(0xBEEF)))));

        // A live timed lock still accepts a direct deposit and a reward claim.
        ve.deposit_for(2, 5 ether);
        (uint256 a2,,) = ve.locked(2);
        assertEq(a2, 15 ether, "live timed lock credited 5");
        dist.fund(2, 20 ether);
        assertEq(dist.claim(2), 20 ether, "claim 20");
        (a2,,) = ve.locked(2);
        assertEq(a2, 35 ether, "live timed lock credited the reward");
        assertEq(ve.perpetuallyLockedBalance(), 0, "timed deposits do not touch the perpetual balance");

        // An expired timed lock is still rejected by deposit_for ...
        vm.expectRevert(bytes("Cannot add to expired lock. Withdraw"));
        ve.deposit_for(3, 5 ether);
        // ... and its reward is paid to the owner instead.
        dist.fund(3, 7 ether);
        assertEq(dist.claim(3), 7 ether, "claim 7");
        assertEq(token.balanceOf(address(0xBEEF)), 7 ether, "expired lock's owner paid");
        (uint256 a3,,) = ve.locked(3);
        assertEq(a3, 10 ether, "expired lock unchanged");
    }

    function _setLock(address ve, uint256 id, uint256 amount, uint256 end) internal {
        bytes32 base = keccak256(abi.encode(id, uint256(1)));
        vm.store(ve, base, bytes32(amount));
        vm.store(ve, bytes32(uint256(base) + 1), bytes32(end));
        vm.store(ve, bytes32(uint256(base) + 2), bytes32(0));
    }
}

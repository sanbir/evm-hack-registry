// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakeJoin.cage takes a
// status and writes live = status, the fix DAM Finance shipped after Halborn HAL-01.
// The Exploit sends the same cage() calldata as before (it reaches the old selector
// through IStakeJoinV1, because the patched contract no longer has cage()).
import "../patch/src/test/50695-user-funds-may-get-locked-in-join-contracts-halborn-damfinan.sol";

// Patch verification for finding 50695 (cage locks joined tokens with no way to exit).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/50695-user-funds-may-get-locked-in-join-contracts-halborn-damfinan_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding50695PatchTest is Test {
    /// Same attack, patched StakeJoin: the no-argument cage() hits no function and
    /// reverts, so the join is never paused and the 1,000 tokens are not locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        StakeJoin buggy = e.buggy();
        Harm harm = e.harm();

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(token.balanceOf(address(buggy)), 0, "join holds nothing");
        assertEq(token.balanceOf(address(e)), e.N() * 2, "user still holds both deposits");
        assertEq(buggy.staked(address(e)), 0, "no stake recorded");
        assertEq(buggy.live(), 1, "join still live");
        assertEq(harm.balanceOf(e.SINK()), 0, "no locked marker");
        assertEq(e.locked(), 0, "harm not recorded");
        assertFalse(e.exitReverted(), "exit was never attempted");
    }

    /// An honest user can still join and exit while live. cage(0) pauses the join;
    /// cage(1) makes it live again and exit returns the 1,000 tokens.
    function test_patched_cageResumeLetsUserExit() public {
        Token token = new Token();
        StakeJoin join = new StakeJoin(address(token));
        uint256 n = 1000 ether;

        token.mint(address(this), n);
        token.approve(address(join), n);
        join.join(address(this), n);
        assertEq(token.balanceOf(address(join)), n, "joined");
        assertEq(join.staked(address(this)), n, "stake recorded");
        assertEq(join.live(), 1, "starts live");

        join.cage(0);
        assertEq(join.live(), 0, "paused");
        vm.expectRevert(bytes("CollateralJoin/not-live"));
        join.exit(address(this), n);
        assertEq(token.balanceOf(address(join)), n, "paused: tokens stay");

        join.cage(1);
        assertEq(join.live(), 1, "resumed");
        join.exit(address(this), n);
        assertEq(token.balanceOf(address(this)), n, "tokens returned");
        assertEq(token.balanceOf(address(join)), 0, "join empty");
        assertEq(join.staked(address(this)), 0, "stake cleared");
    }
}

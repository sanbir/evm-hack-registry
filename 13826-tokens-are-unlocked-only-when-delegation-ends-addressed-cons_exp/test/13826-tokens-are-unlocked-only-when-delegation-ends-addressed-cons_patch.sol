// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BuggyState.delegatePurchased no
// longer makes the unlock decision, and BuggyState.claim applies the legal rule (90 days passed
// and at least half of the purchased tokens delegated) every time it is called, then deletes the
// lock, as SKALE's TokenLaunchLocker.calculateLockedAmount does. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/13826-tokens-are-unlocked-only-when-delegation-ends-addressed-cons.sol";

// Patch verification for finding 13826 (purchased SKL unlocks only when every purchased token is
// delegated, and only inside the delegation callback). The control (the 1,000 SKL stays locked
// on the original code) is the PoC's own test,
// test/13826-tokens-are-unlocked-only-when-delegation-ends-addressed-cons_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding13826PatchTest is Test {
    uint256 internal constant N = 1000 ether;
    uint256 internal constant DELEGATED = 600 ether;

    /// Same run, patched state: 600 of 1,000 delegated past 90 days now unlocks, so the buggy
    /// claim pays and the run's assertion that it cannot (`require(!buggyClaimed)`) reverts.
    function test_patched_exploitBlocked() public {
        vm.warp(8_000_000);
        Exploit e = new Exploit();
        Cash cash = e.cash();
        BuggyState buggy = e.buggy();
        address holder = address(e.holder());

        vm.expectRevert(bytes("buggy claim"));
        e.run();

        // The same state the run builds: 1,000 purchased, 600 delegated, timestamp past 90 days.
        buggy.buy(holder, N);
        buggy.delegatePurchased(holder, DELEGATED);
        assertEq(buggy.unlocked(holder), 0, "nothing unlocked at delegation time");

        // The tokens are no longer frozen: the holder's claim pays the full 1,000 SKL.
        uint256 paid = buggy.claim(holder);
        assertEq(paid, N, "claim pays the purchased amount");
        assertEq(cash.balanceOf(holder), N, "holder received 1,000 SKL");
        assertEq(cash.balanceOf(address(buggy)), 0, "nothing left locked in the state");
        assertEq(buggy.purchased(holder), 0, "lock deleted");

        // The lock is gone, so a second claim cannot pay again.
        vm.expectRevert(bytes("locked"));
        buggy.claim(holder);

        console2.log("patched claim");
        console2.log(paid);
    }

    /// The rule itself: no unlock before 90 days, none with less than half delegated, an unlock
    /// once a later delegation crosses half, and the boundary values (exactly half, exactly 90 days).
    function test_patched_unlockFollowsNinetyDayHalfRule() public {
        Cash cash = new Cash();
        BuggyState s = new BuggyState(address(cash));
        address holder = address(0xB0B);

        // Before 90 days: fully delegated is still locked (the old code unlocked it at once).
        vm.warp(90 days - 1);
        s.buy(holder, N);
        s.delegatePurchased(holder, N);
        assertEq(s.unlocked(holder), 0, "no instant unlock");
        vm.expectRevert(bytes("locked"));
        s.claim(holder);

        // Exactly 90 days, fully delegated: unlocks and pays.
        vm.warp(90 days);
        assertEq(s.claim(holder), N, "90 days + all delegated");
        assertEq(cash.balanceOf(holder), N, "paid");

        // A second holder past 90 days with less than half delegated stays locked ...
        address alice = address(0xA11CE);
        vm.warp(200 days);
        s.buy(alice, N);
        s.delegatePurchased(alice, 499 ether);
        vm.expectRevert(bytes("locked"));
        s.claim(alice);
        assertEq(s.purchased(alice), N, "still locked");

        // ... until a later delegation reaches exactly half: the next claim re-checks and pays.
        s.delegatePurchased(alice, 1 ether);
        assertEq(s.claim(alice), N, "exactly half after 90 days unlocks");
        assertEq(cash.balanceOf(alice), N, "alice paid");
        assertEq(cash.balanceOf(address(s)), 0, "both purchases paid out");
    }
}

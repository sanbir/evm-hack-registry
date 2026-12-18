// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BuggyState.onDelegationEnd puts the
// ended amount back into purchased and unlocks only when totalDelegated >= purchased, moving the
// purchased balance to unlocked. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/13827-tokens-after-delegation-should-not-be-unlocked-automatically.sol";

// Patch verification for finding 13827 (ending a delegation unlocks tokens that are still locked).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/13827-tokens-after-delegation-should-not-be-unlocked-automatically_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding13827PatchTest is Test {
    /// Same attack, patched TokenState: the ended 1,000 SKL returns to purchased, nothing is
    /// unlocked, and the holder's claim reverts with "locked".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Cash cash = e.cash();
        BuggyState state = e.buggy();
        address holder = address(e.holder());

        vm.expectRevert(bytes("locked"));
        e.run();

        // The holder got nothing; the state still holds the delegated 1,000 SKL.
        assertEq(cash.balanceOf(holder), 0, "holder paid nothing");
        assertEq(cash.balanceOf(address(state)), e.N(), "state keeps the 1,000");
        assertEq(e.withdrawn(), 0, "nothing withdrawn");

        // The same delegation end, outside the reverted run: the 1,000 goes back to purchased.
        state.onDelegationEnd(holder, e.N());
        assertEq(state.purchased(holder), e.PURCHASED() + e.N(), "6,000 purchased");
        assertEq(state.totalDelegated(holder), 0, "no delegation left");
        assertEq(state.unlocked(holder), 0, "nothing unlocked");
        vm.expectRevert(bytes("locked"));
        state.claim(holder);

        console2.log("patched purchased after delegation end");
        console2.log(state.purchased(holder));
        console2.log("patched unlocked");
        console2.log(state.unlocked(holder));
    }

    /// Unlocking still works: once totalDelegated >= purchased after a delegation end, the
    /// purchased balance moves to unlocked and the holder can claim it.
    function test_patched_unlocksWhenDelegatedCoversPurchased() public {
        Cash cash = new Cash();
        BuggyState state = new BuggyState(address(cash));
        address holder = address(new Holder());
        state.seed(holder, 500 ether, 3000 ether);

        // 1,000 of 3,000 ends: totalDelegated 2,000 >= purchased 500 + 1,000 = 1,500 -> unlock.
        state.onDelegationEnd(holder, 1000 ether);
        assertEq(state.totalDelegated(holder), 2000 ether, "delegated");
        assertEq(state.purchased(holder), 0, "purchased moved out");
        assertEq(state.unlocked(holder), 1500 ether, "unlocked");

        assertEq(state.claim(holder), 1500 ether, "claimed");
        assertEq(cash.balanceOf(holder), 1500 ether, "holder paid");
        assertEq(state.unlocked(holder), 0, "unlocked spent");
        vm.expectRevert(bytes("locked"));
        state.claim(holder);
    }

    /// Partial ends stay locked until the condition holds, then the whole lock is released once.
    function test_patched_partialEndsStayLockedUntilCondition() public {
        Cash cash = new Cash();
        BuggyState state = new BuggyState(address(cash));
        address holder = address(new Holder());
        state.seed(holder, 1000 ether, 2000 ether);

        // 500 ends: totalDelegated 1,500 >= purchased 1,500 -> unlocked 1,500.
        state.onDelegationEnd(holder, 500 ether);
        assertEq(state.unlocked(holder), 1500 ether, "first end unlocks");
        assertEq(state.purchased(holder), 0, "purchased cleared");

        // Next 1,000 ends: totalDelegated 500 >= purchased 1,000 fails -> stays locked.
        state.onDelegationEnd(holder, 1000 ether);
        assertEq(state.purchased(holder), 1000 ether, "back in purchased");
        assertEq(state.unlocked(holder), 1500 ether, "no extra unlock");
        assertEq(state.claim(holder), 1500 ether, "claims only the unlocked part");
    }
}

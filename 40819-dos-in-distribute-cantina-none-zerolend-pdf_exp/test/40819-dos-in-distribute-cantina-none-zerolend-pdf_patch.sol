// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeDistributor.checkpointToken
// calls _checkpointToken only when a day has passed, and returns otherwise. That is the
// Cantina 3.1.4 recommendation. The corrected branch is unchanged. Everything else is
// the vulnerable file, including Exploit.run.
import "../patch/src/test/40819-dos-in-distribute-cantina-none-zerolend-pdf.sol";

// Patch verification for finding 40819 (distribute reverts after a same-day checkpoint).
// The control (the epoch sticks on the original code) is the PoC's own test,
// test/40819-dos-in-distribute-cantina-none-zerolend-pdf_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40819PatchTest is Test {
    uint256 constant TS = 1_700_000_000;

    /// Same run, patched distributor: the second checkpoint does not revert, so
    /// distribute pays and run()'s stuck-funds check reverts. Nothing stays in staking.
    function test_patched_exploitBlocked() public {
        vm.warp(TS);
        Exploit e = new Exploit();
        Stack s = e.stack();
        assertEq(s.token().balanceOf(address(s.staking())), 0, "setup staking");
        assertEq(s.token().balanceOf(s.user()), 0, "setup user");
        assertEq(s.fees().lastTokenTime(), 0, "setup checkpoint");

        vm.expectRevert(bytes("distributed"));
        e.run();

        assertFalse(s.distributed(), "rolled back");
        assertEq(s.token().balanceOf(address(s.staking())), 0, "nothing stuck");
        assertEq(s.token().balanceOf(s.user()), 0, "user unchanged");
        assertEq(s.fees().lastTokenTime(), 0, "checkpoint rolled back");

        // The same sequence, without run()'s stuck-funds requires, pays the epoch.
        s.go();
        assertTrue(s.distributed(), "distribute ran");
        assertEq(s.token().balanceOf(address(s.staking())), 0, "staking emptied");
        assertEq(s.token().balanceOf(s.user()), 1000e18, "user received the epoch");
        assertEq(s.fees().lastTokenTime(), TS, "first checkpoint kept");
        console2.log("patched user balance");
        console2.log(s.token().balanceOf(s.user()));
        console2.log("patched staking balance");
        console2.log(s.token().balanceOf(address(s.staking())));
    }

    /// A checkpoint already taken today does not block payment, and a checkpoint
    /// after the deadline still records the new timestamp.
    function test_patched_sameDayCheckpointStillPays() public {
        vm.warp(TS);
        Stack s = new Stack(false);

        // No prior checkpoint: the deadline has passed, so distribute records it and pays.
        s.token().mint(address(s.staking()), 1000e18);
        s.staking().distribute();
        assertEq(s.fees().lastTokenTime(), TS, "fresh checkpoint");
        assertEq(s.token().balanceOf(address(s.fees())), 1000e18, "epoch forwarded");
        s.fees().claim(s.user());
        assertEq(s.token().balanceOf(s.user()), 1000e18, "user paid");
        assertEq(s.token().balanceOf(address(s.staking())), 0, "staking empty");

        // A second checkpoint in the same block is a no-op, and a second distribute still pays.
        s.fees().checkpointToken();
        assertEq(s.fees().lastTokenTime(), TS, "same-day checkpoint unchanged");
        s.token().mint(address(s.staking()), 1000e18);
        s.staking().distribute();
        s.fees().claim(s.user());
        assertEq(s.token().balanceOf(s.user()), 2000e18, "second epoch paid");
        assertEq(s.token().balanceOf(address(s.staking())), 0, "staking empty again");
        assertEq(s.fees().lastTokenTime(), TS, "checkpoint still the first timestamp");

        // After the deadline, checkpointToken records the new time.
        uint256 later = TS + 1 days + 1;
        vm.warp(later);
        s.fees().checkpointToken();
        assertEq(s.fees().lastTokenTime(), later, "next-day checkpoint");
        s.token().mint(address(s.staking()), 1000e18);
        s.staking().distribute();
        s.fees().claim(s.user());
        assertEq(s.token().balanceOf(s.user()), 3000e18, "third epoch paid");
        assertEq(s.token().balanceOf(address(s.staking())), 0, "staking empty after the next day");
        console2.log("user after three epochs");
        console2.log(s.token().balanceOf(s.user()));
        console2.log("lastTokenTime");
        console2.log(s.fees().lastTokenTime());
    }
}

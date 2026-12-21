// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): epochEmission now
// calls _onlyMinter, the fix Hyperstable shipped. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/55693-h-02-emissionschedulerepochemission-lacks-access-control-and.sol";

// Patch verification for finding 55693 (epochEmission lacks access control).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55693-h-02-emissionschedulerepochemission-lacks-access-control-and_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55693PatchTest is Test {
    uint256 internal constant PEG = 1_000_000 ether;
    uint256 internal constant OWED = 200 ether;

    /// Same attack, patched scheduler: the stranger's epochEmission reverts
    /// OnlyMinter, lastEpoch stays unset, and the minter can still mint 200.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EmissionScheduler open = e.openSched();
        EmitToken token = e.emitToken();
        Holder stakers = e.stakers();
        uint256 lastBefore = open.lastEpoch();

        vm.expectRevert(EmissionScheduler.OnlyMinter.selector);
        e.run();

        assertEq(open.lastEpoch(), lastBefore, "epoch not consumed");
        assertEq(token.balanceOf(address(stakers)), 0, "no mint during reverted run");
        assertEq(e.wiped().balanceOf(address(e)), 0, "no wiped receipt");

        uint256 minted = e.minter().pull(open, token, address(stakers), PEG, 0);
        assertEq(minted, OWED, "minter still mints 200");
        assertEq(token.balanceOf(address(stakers)), OWED, "stakers paid 200");
        assertTrue(open.lastEpoch() != lastBefore, "minter consumed the epoch");
    }

    /// The minter can still compute and mint the epoch emission. A stranger
    /// cannot write lastEpoch, and a second minter call in the same epoch
    /// returns zero as the original function did.
    function test_patched_minterStillSettlesEpoch() public {
        Minter minter = new Minter();
        EmissionScheduler sched = new EmissionScheduler(address(minter), false);
        EmitToken token = new EmitToken();
        Holder stakers = new Holder();

        vm.expectRevert(EmissionScheduler.OnlyMinter.selector);
        sched.epochEmission(PEG, 0);
        assertEq(sched.lastEpoch(), type(uint256).max, "stranger did not write lastEpoch");

        uint256 minted = minter.pull(sched, token, address(stakers), PEG, 0);
        assertEq(minted, OWED, "first minter call returns 200");
        assertEq(token.balanceOf(address(stakers)), OWED, "stakers received 200");
        assertEq(sched.lastEpochEmission(), OWED, "emission stored");

        uint256 again = minter.pull(sched, token, address(stakers), PEG, 0);
        assertEq(again, 0, "same epoch returns 0");
        assertEq(token.balanceOf(address(stakers)), OWED, "no second mint");
    }
}

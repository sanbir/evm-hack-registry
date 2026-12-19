// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): setFlagger reuses a
// flaggerId only after SECOND_LIQUIDATION_TIME, as the CodeHawks recommendation
// asks. Everything else is the vulnerable file, including Exploit.run().
import "../patch/src/test/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git.sol";

// Patch verification for finding 27465 (setFlagger reuses a flaggerId at the
// first liquidation time). The control (the hijack succeeds on the original
// code) is the PoC's own test,
// test/27465-flag-can-be-overriden-by-another-user-codehawks-dittoeth-git_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding27465PatchTest is Test {
    /// Same Exploit.run(), patched manager: the 15-hour reuse does not move
    /// Short1's slot, so the run's own hijack require reverts and the reward
    /// stays in the pool. Replaying those calls shows Flagger1 still liquidates.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        MarginCallManager mgr = e.mgr();

        vm.expectRevert(bytes("flaggerId slot was not hijacked"));
        e.run();

        assertEq(token.balanceOf(address(e.flagger2())), 0, "hijacker received nothing");
        assertEq(token.balanceOf(address(mgr)), 1000, "reward pool untouched");
        assertEq(e.flagger2Reward(), 0);
        assertFalse(e.flagger2LiquidateSucceeded());
        assertFalse(e.flagger1LiquidateSucceeded());
        console2.log("pool after rejected run");
        console2.log(token.balanceOf(address(mgr)));
        console2.log("flagger2 balance after rejected run");
        console2.log(token.balanceOf(address(e.flagger2())));

        // Same steps, without the exploit's buggy-outcome requires.
        e.flagger1().flagShort(1, 0);
        (uint256 short1FlaggerId) = mgr.shortRecords(1);
        assertEq(mgr.getFlagger(short1FlaggerId), address(e.flagger1()));
        mgr.__test_advanceTime(15);
        e.flagger2().flagShort(2, uint16(short1FlaggerId));
        assertEq(mgr.getFlagger(short1FlaggerId), address(e.flagger1()), "short1 slot stays with flagger1");
        (uint256 short2FlaggerId) = mgr.shortRecords(2);
        assertEq(short2FlaggerId, 2, "unrelated short minted a fresh id");
        assertEq(mgr.getFlagger(short2FlaggerId), address(e.flagger2()));

        (bool stolen,) = e.flagger2().tryLiquidate(1);
        assertFalse(stolen, "flagger2 cannot liquidate short1");
        (bool ok, uint256 reward) = e.flagger1().tryLiquidate(1);
        assertTrue(ok, "flagger1 liquidates his own short");
        assertEq(reward, 100);
        assertEq(token.balanceOf(address(e.flagger1())), 100);
        assertEq(token.balanceOf(address(e.flagger2())), 0);
        assertEq(token.balanceOf(address(mgr)), 900);

        console2.log("flagger1 reward");
        console2.log(reward);
        console2.log("flagger2 balance");
        console2.log(token.balanceOf(address(e.flagger2())));
        console2.log("pool after flagger1 liquidates");
        console2.log(token.balanceOf(address(mgr)));
    }

    /// Inside the exclusive window the original flagger keeps the slot and the
    /// reward. After SECOND_LIQUIDATION_TIME the same hint reuses the id, which
    /// is the recycle the threshold is supposed to allow.
    function test_patched_exclusiveWindowThenReuse() public {
        MockToken token = new MockToken();
        MarginCallManager mgr = new MarginCallManager(token);
        Actor flagger1 = new Actor(mgr);
        Actor flagger2 = new Actor(mgr);
        Actor flagger3 = new Actor(mgr);
        token.mint(address(mgr), 1000);

        flagger1.flagShort(1, 0);
        (uint256 id1) = mgr.shortRecords(1);
        assertEq(id1, 1);
        assertEq(mgr.getFlagger(id1), address(flagger1));

        // Exactly SECOND_LIQUIDATION_TIME: the check is strict >, so no reuse.
        mgr.__test_advanceTime(20);
        flagger2.flagShort(2, uint16(id1));
        assertEq(mgr.getFlagger(id1), address(flagger1), "equal to the threshold does not reuse");
        (uint256 id2) = mgr.shortRecords(2);
        assertEq(id2, 2);
        assertEq(mgr.getFlagger(id2), address(flagger2));

        (bool early,) = flagger2.tryLiquidate(1);
        assertFalse(early, "flagger2 has no claim on short1");
        (bool ok, uint256 reward) = flagger1.tryLiquidate(1);
        assertTrue(ok, "flagger1 liquidates during the exclusive window");
        assertEq(reward, mgr.LIQUIDATION_REWARD());
        assertEq(token.balanceOf(address(flagger1)), 100);
        assertEq(token.balanceOf(address(flagger2)), 0);
        assertEq(token.balanceOf(address(mgr)), 900);

        // One hour later the original slot is inactive and may be reused.
        mgr.__test_advanceTime(1);
        flagger3.flagShort(3, uint16(id1));
        (uint256 id3) = mgr.shortRecords(3);
        assertEq(id3, id1, "hint id reused after the second liquidation time");
        assertEq(mgr.flaggerIdCounter(), 2, "reuse does not mint");
        assertEq(mgr.getFlagger(id1), address(flagger3));
        (bool recycled, uint256 recycledReward) = flagger3.tryLiquidate(3);
        assertTrue(recycled, "new holder of the recycled id can liquidate that short");
        assertEq(recycledReward, 100);
        assertEq(token.balanceOf(address(flagger3)), 100);
        assertEq(token.balanceOf(address(mgr)), 800);

        console2.log("flagger1 reward inside window");
        console2.log(reward);
        console2.log("recycled id");
        console2.log(id3);
        console2.log("flagger3 reward");
        console2.log(recycledReward);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RevenueHandler keeps
// `accountedBalance`, the revenue already recorded but not yet claimed. checkpoint()
// records only `thisBalance - accountedBalance` as new revenue, and claim() lowers
// `accountedBalance` by what it pays out. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/38176-revenuehandlercheckpoint-counts-unclaimed-rewards-as-new-rew.sol";

// Patch verification for finding 38176 (RevenueHandler.checkpoint counts unclaimed
// rewards as new rewards). The control (the attack succeeds on the original code) is
// the PoC's own test, test/38176-revenuehandlercheckpoint-counts-unclaimed-rewards-as-new-rew_exp.sol.
//
// Run offline: forge test --offline -vv
contract RevenueDoubleCountPatchTest is Test {
    address constant USER1 = address(0xACC1);
    address constant USER2 = address(0xACC2);

    /// Same attack, patched RevenueHandler: epoch 2 is recorded as the 100 BAL that
    /// arrived, not the 150 BAL balance, so run()'s own check that the double count
    /// happened fails and the whole run reverts. Then the same sequence step by step:
    /// user1 gets exactly 100 BAL and user2's late claim pays the other 100 BAL.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockBAL bal = e.bal();
        RevenueHandler rh = e.revenueHandler();

        vm.expectRevert(bytes("harm not demonstrated: epoch 2 should double-count user2's unclaimed share"));
        e.run();
        assertEq(bal.balanceOf(USER1), 0, "run() rolled back: user1 kept nothing");
        assertEq(rh.epochRevenues(1), 0, "run() rolled back: no epoch recorded");

        // The same calls run() makes, without its assertions, against the patched handler.
        bal.mint(address(rh), 100 ether);
        rh.checkpoint();
        rh.claim(USER1); // user1 claims promptly, user2 does not
        bal.mint(address(rh), 100 ether);
        rh.advanceEpoch();
        rh.checkpoint();

        assertEq(rh.epochRevenues(2), 100 ether, "epoch 2 records only the 100 BAL that arrived");
        assertEq(rh.claimable(USER1), 50 ether, "user1 is owed only epoch 2's half");
        assertEq(rh.claimable(USER2), 100 ether, "user2 is owed both halves");

        rh.claim(USER1);
        assertEq(bal.balanceOf(USER1), 100 ether, "user1 ends with the fair 100 BAL, not 125");

        rh.claim(USER2); // reverted with "Not enough revenue to claim" on the original code
        assertEq(bal.balanceOf(USER2), 100 ether, "late claimer user2 gets the full 100 BAL");
        assertEq(bal.balanceOf(address(rh)), 0, "all 200 BAL paid out, nothing over-promised");
        assertEq(rh.accountedBalance(), 0, "no recorded revenue left unclaimed");
    }

    /// Honest flow with uneven claim timing over three epochs: user2 claims only once at
    /// the end, user1 claims every epoch. Both get exactly half of everything deposited,
    /// and the recorded revenue always equals what really arrived.
    function test_patched_lateClaimerGetsFairShare() public {
        MockBAL bal = new MockBAL();
        RevenueHandler rh = new RevenueHandler(bal);

        uint256[3] memory inflow = [uint256(100 ether), 60 ether, 40 ether];
        for (uint256 i = 0; i < 3; i++) {
            bal.mint(address(rh), inflow[i]);
            if (i > 0) rh.advanceEpoch();
            rh.checkpoint();
            assertEq(rh.epochRevenues(i + 1), inflow[i], "each epoch records exactly its inflow");
            rh.claim(USER1);
        }
        assertEq(bal.balanceOf(USER1), 100 ether, "user1: half of 200 BAL");
        assertEq(rh.claimable(USER2), 100 ether, "user2 owed half of 200 BAL");
        assertEq(rh.accountedBalance(), 100 ether, "user2's unclaimed share is tracked");
        assertEq(bal.balanceOf(address(rh)), 100 ether, "and is really held");

        rh.claim(USER2);
        assertEq(bal.balanceOf(USER2), 100 ether, "user2: half of 200 BAL");
        assertEq(bal.balanceOf(address(rh)), 0, "contract fully paid out");
    }

    /// A checkpoint with no new inflow records nothing, even though the contract still
    /// holds unclaimed revenue from the previous epoch.
    function test_patched_checkpointWithoutInflowRecordsNothing() public {
        MockBAL bal = new MockBAL();
        RevenueHandler rh = new RevenueHandler(bal);

        bal.mint(address(rh), 100 ether);
        rh.checkpoint();
        rh.advanceEpoch();
        rh.checkpoint();
        assertEq(rh.epochRevenues(2), 0, "unclaimed 100 BAL is not recorded again");
        assertEq(rh.claimable(USER1), 50 ether);
        assertEq(rh.claimable(USER2), 50 ether);
    }
}

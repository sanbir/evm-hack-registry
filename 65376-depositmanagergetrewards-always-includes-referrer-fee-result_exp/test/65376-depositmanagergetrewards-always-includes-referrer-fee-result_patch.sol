// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DepositManagerBuggy only
// accrues a referral reward when the player has a referrer, keeps the total owed to
// referrers in `totalReferralRewards`, and getRewards deducts that total instead of a
// flat REFERRER_FEE. Everything else is the vulnerable file, including the Exploit.
import {
    Exploit,
    DepositManagerBuggy,
    MiniToken
} from "../patch/src/test/65376-depositmanagergetrewards-always-includes-referrer-fee-result.sol";

// Patch verification for finding 65376 (getRewards always deducts REFERRER_FEE).
// The control (2% stranded on the original code) is the PoC's own test,
// test/65376-depositmanagergetrewards-always-includes-referrer-fee-result_exp.sol.
//
// Run: forge test --offline -vv
contract GetRewardsReferrerFeePatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant WINNER = 0x1111111111111111111111111111111111111111;
    address internal constant CREATOR = 0x0000000000000000000000000000000000000C0C;
    address internal constant PROTOCOL = 0x0000000000000000000000000000000000000d01;
    address internal constant REFERRER = 0x000000000000000000000000000000000000bEEF;

    uint256 internal constant GAME = 1;
    uint256 internal constant TICKET = 100 ether;
    uint256 internal constant PLAYERS = 10;
    uint256 internal constant CREATOR_FEE = 500;

    /// Same run, patched manager: with no referrers the winner's reward is the full 90%,
    /// nothing is left behind, so the PoC's "2% stranded" check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit(); // same setup: 10 players join with no referrer
        DepositManagerBuggy mgr = DepositManagerBuggy(e.managerAddr());
        MiniToken token = MiniToken(e.tokenAddr());
        MiniToken marker = MiniToken(e.markerAddr());
        assertEq(token.balanceOf(address(mgr)), 1000 ether, "setup: pool collected");
        assertEq(mgr.referralRewards(GAME, address(0)), 0, "no referral accrued to address(0)");
        assertEq(mgr.totalReferralRewards(GAME), 0, "no referral owed");

        vm.expectRevert(bytes("residual must equal REFERRER_FEE slice"));
        e.run();
        assertEq(marker.balanceOf(SINK), 0, "nothing marked as locked");

        // Replay the run's payout steps on the patched manager: everything is paid out.
        uint256 reward = mgr.getRewards(GAME);
        assertEq(reward, 900 ether, "winner gets the full 90%");
        mgr.distributeRewards(GAME, WINNER, reward);
        mgr.distributeFees(GAME, CREATOR, PROTOCOL);
        assertEq(token.balanceOf(WINNER), 900 ether, "winner paid 900e18");
        assertEq(token.balanceOf(CREATOR), 50 ether, "creator paid 5%");
        assertEq(token.balanceOf(PROTOCOL), 50 ether, "protocol paid 5%");
        assertEq(token.balanceOf(address(mgr)), 0, "nothing stranded in the manager");
    }

    /// Referrals still work: referred tickets still reserve 2% for the referrer, the
    /// winner gets the rest, the referrer can claim, and the manager ends empty.
    function test_patched_referrersStillPaid() public {
        MiniToken token = new MiniToken("Game", "GAME");
        DepositManagerBuggy mgr = new DepositManagerBuggy();
        mgr.createGamePool(GAME, TICKET, CREATOR_FEE, address(token));
        token.mint(address(this), TICKET * PLAYERS);
        token.approve(address(mgr), type(uint256).max);
        for (uint256 i = 0; i < PLAYERS; i++) {
            mgr.payEntryFee(GAME, i < 4 ? REFERRER : address(0)); // 4 referred, 6 not
        }

        // 4 referred tickets owe 4 * 100e18 * 2% = 8e18 to the referrer.
        assertEq(mgr.totalReferralRewards(GAME) / mgr.BASIS_POINTS(), 8 ether, "8e18 owed to referrer");
        uint256 reward = mgr.getRewards(GAME);
        assertEq(reward, 892 ether, "winner gets 90% minus the 8e18 referral");

        vm.prank(REFERRER);
        mgr.claimReferralReward(GAME);
        assertEq(token.balanceOf(REFERRER), 8 ether, "referrer claims 8e18");
        assertEq(mgr.getRewards(GAME), reward, "claim does not change the winner's reward");

        mgr.distributeRewards(GAME, WINNER, reward);
        mgr.distributeFees(GAME, CREATOR, PROTOCOL);
        assertEq(token.balanceOf(WINNER), 892 ether, "winner paid");
        assertEq(token.balanceOf(CREATOR), 50 ether, "creator paid 5%");
        assertEq(token.balanceOf(PROTOCOL), 50 ether, "protocol paid 5%");
        assertEq(token.balanceOf(address(mgr)), 0, "every token paid out");
    }

    /// When every player was referred, the payout is the same 88% as the original code.
    function test_patched_allReferredUnchanged() public {
        MiniToken token = new MiniToken("Game", "GAME");
        DepositManagerBuggy mgr = new DepositManagerBuggy();
        mgr.createGamePool(GAME, TICKET, CREATOR_FEE, address(token));
        token.mint(address(this), TICKET * PLAYERS);
        token.approve(address(mgr), type(uint256).max);
        for (uint256 i = 0; i < PLAYERS; i++) {
            mgr.payEntryFee(GAME, REFERRER);
        }
        assertEq(mgr.getRewards(GAME), 880 ether, "88%, as with a flat REFERRER_FEE");
        mgr.distributeRewards(GAME, WINNER, 880 ether);
        mgr.distributeFees(GAME, CREATOR, PROTOCOL);
        vm.prank(REFERRER);
        mgr.claimReferralReward(GAME);
        assertEq(token.balanceOf(REFERRER), 20 ether, "referrer claims 2%");
        assertEq(token.balanceOf(address(mgr)), 0, "every token paid out");
    }
}

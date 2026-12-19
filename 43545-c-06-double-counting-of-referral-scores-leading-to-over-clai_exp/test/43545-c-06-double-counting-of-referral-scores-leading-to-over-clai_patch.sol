// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BunniToken.mint
// accrues the destination referrer before moving score onto it, as Bunni shipped
// for C-06 (commit 4deb883). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs. BunniTokenFixed is left
// unchanged.
import "../patch/src/test/43545-c-06-double-counting-of-referral-scores-leading-to-over-clai.sol";

// Patch verification for finding 43545 (double counting of referral scores).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43545-c-06-double-counting-of-referral-scores-leading-to-over-clai_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43545PatchTest is Test {
    /// Same attack, patched token: the moved score does not earn the index that
    /// was already distributed, so run()'s 1.05 ether check reverts and the
    /// extra 0.55 FEE stays in the reward contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BunniToken bunni = e.bunni();
        RewardToken reward = e.reward();
        Depositor depositor = e.depositor();

        assertEq(reward.balanceOf(address(bunni)), 0.55 ether, "setup: extra reserve");
        assertEq(reward.balanceOf(address(depositor)), 1 ether, "setup: distribution pot");
        assertEq(reward.balanceOf(address(e)), 0, "setup: exploit holds 0");

        vm.expectRevert(bytes("overclaim"));
        e.run();

        // run() rolled back: the constructor balances remain, nothing was paid out.
        assertEq(reward.balanceOf(address(e)), 0, "exploit paid nothing");
        assertEq(reward.balanceOf(address(bunni)), 0.55 ether, "reserve intact");
        assertEq(reward.balanceOf(address(depositor)), 1 ether, "distribution pot intact");
        assertEq(bunni.scoreOf(1), 0, "no score booked");
        assertEq(bunni.scoreOf(2), 0, "no score booked");
        assertEq(e.taken(), 0, "claim not recorded");
    }

    /// Honest referral rewards still pay: two equal scores split a 1 FEE
    /// distribution, and a later referrer switch does not inflate the claim.
    function test_patched_switchPaysFairShare() public {
        RewardToken reward = new RewardToken();
        BunniToken bunni = new BunniToken(reward);
        Depositor depositor = new Depositor();
        address sink = address(new Depositor());
        bunni.setReferrerAddress(1, sink);
        bunni.setReferrerAddress(2, address(this));
        bunni.setReserve(address(this));
        reward.mint(address(this), 1 ether);
        reward.approve(address(bunni), type(uint256).max);

        bunni.mint(address(this), 1 ether, 1);
        depositor.mint(address(bunni), address(depositor), 1 ether, 2);
        bunni.distributeReferralRewards(1 ether);

        uint256 first = bunni.claimReferralRewards(1);
        assertEq(first, 0.5 ether, "referrer1 still 0.5");
        assertEq(reward.balanceOf(sink), 0.5 ether, "sink received referrer1 share");

        bunni.mint(address(this), 0.1 ether, 2);
        assertEq(bunni.scoreOf(1), 0, "score left referrer1");
        assertEq(bunni.scoreOf(2), 2.1 ether, "score moved onto referrer2");

        uint256 second = bunni.claimReferralRewards(2);
        assertEq(second, 0.5 ether, "referrer2 stays at 0.5");
        assertEq(reward.balanceOf(address(this)), 0.5 ether, "no double pay");
        assertEq(bunni.claimable(2), 0, "nothing left to claim");
    }
}

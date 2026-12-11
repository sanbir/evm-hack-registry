// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RebaseReward.incentivize
// accepts only Kitten, like notifyRewardAmount, which is what KittenSwap's deployed
// RebaseReward does (non-Kitten incentives revert with NotKitten()). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58065-c-01-rebasereward-fails-because-of-incorrect-token-handling.sol";

// Patch verification for finding 58065 (KittenSwap C-01, RebaseReward pays every reward
// token out as Kitten). The control (user1 drains all Kitten on the original code) is the
// PoC's own test, test/58065-c-01-rebasereward-fails-because-of-incorrect-token-handling_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58065PatchTest is Test {
    /// Same run, patched RebaseReward: the non-Kitten incentive is refused, so no
    /// OTHER-denominated reward entry exists that could be paid out as Kitten.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 kitten = e.kitten();
        MockERC20 other = e.otherToken();
        VotingEscrow ve = e.ve();
        RebaseReward rebase = e.rebase();

        vm.expectRevert(bytes("only kitten"));
        e.run();

        // The whole run was rolled back: nothing locked for either veNFT, no tokens moved.
        assertEq(ve.locked(e.TOKEN_ID_1()), 0, "user1 locked nothing");
        assertEq(ve.locked(e.TOKEN_ID_2()), 0, "user2 locked nothing");
        assertEq(kitten.balanceOf(address(ve)), 0, "no Kitten pulled into ve");
        assertEq(other.balanceOf(address(rebase)), 0, "no OTHER stuck in RebaseReward");
        assertEq(rebase.tokenRewards(rebase.PERIOD(), address(other)), 0, "no OTHER reward entry");
        assertFalse(rebase.isReward(address(other)), "OTHER never added as a reward token");

        // The same state the exploit builds, step by step: the OTHER incentive is refused,
        // and the 1e18 Kitten reward is then split fairly between the two equal voters.
        rebase.deposit(1 ether, e.TOKEN_ID_1());
        rebase.deposit(1 ether, e.TOKEN_ID_2());
        other.mint(address(this), 1 ether);
        other.approve(address(rebase), 1 ether);
        vm.expectRevert(bytes("only kitten"));
        rebase.incentivize(address(other), 1 ether);

        kitten.mint(address(this), 1 ether);
        kitten.approve(address(rebase), 1 ether);
        rebase.notifyRewardAmount(address(kitten), 1 ether);

        rebase.getRewardForTokenId(e.TOKEN_ID_1());
        rebase.getRewardForTokenId(e.TOKEN_ID_2());
        assertEq(ve.locked(e.TOKEN_ID_1()), 0.5 ether, "user1 gets half the Kitten");
        assertEq(ve.locked(e.TOKEN_ID_2()), 0.5 ether, "user2 gets the other half");
        assertEq(kitten.balanceOf(address(rebase)), 0, "all Kitten distributed");
        assertEq(other.balanceOf(address(this)), 1 ether, "OTHER stays with its owner");
        console2.log("patched: user1 locked", ve.locked(e.TOKEN_ID_1()));
        console2.log("patched: user2 locked", ve.locked(e.TOKEN_ID_2()));
    }

    /// Honest Kitten incentives still work: anyone can add Kitten via incentivize, it is
    /// pooled with the notified Kitten and paid pro rata (1:3 weights) into the ve locks.
    function test_patched_kittenIncentivesStillPaidProRata() public {
        MockERC20 kitten = new MockERC20("Kitten", "KITTEN");
        VotingEscrow ve = new VotingEscrow(kitten);
        RebaseReward rebase = new RebaseReward(kitten, ve);

        rebase.deposit(1 ether, 1);
        rebase.deposit(3 ether, 2);

        address briber = makeAddr("briber");
        kitten.mint(briber, 2 ether);
        vm.startPrank(briber);
        kitten.approve(address(rebase), 2 ether);
        rebase.incentivize(address(kitten), 2 ether);
        vm.stopPrank();

        kitten.mint(address(this), 2 ether);
        kitten.approve(address(rebase), 2 ether);
        rebase.notifyRewardAmount(address(kitten), 2 ether);
        assertEq(rebase.tokenRewards(rebase.PERIOD(), address(kitten)), 4 ether, "4 Kitten pooled");
        assertEq(rebase.rewardTokens(0), address(kitten), "Kitten is the only reward token");

        rebase.getRewardForTokenId(1);
        rebase.getRewardForTokenId(2);
        assertEq(ve.locked(1), 1 ether, "25% weight -> 1 Kitten");
        assertEq(ve.locked(2), 3 ether, "75% weight -> 3 Kitten");
        assertEq(kitten.balanceOf(address(rebase)), 0, "nothing left behind");

        // A second claim pays nothing more (already claimed), and zero incentives still revert.
        rebase.getRewardForTokenId(1);
        assertEq(ve.locked(1), 1 ether, "no double claim");
        vm.expectRevert(bytes("zero"));
        rebase.incentivize(address(kitten), 0);
    }
}

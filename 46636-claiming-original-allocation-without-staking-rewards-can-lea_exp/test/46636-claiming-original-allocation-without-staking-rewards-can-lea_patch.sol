// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UsualSP.claimOriginalAllocation
// calls _updateReward(msg.sender) before it clears the vested staking balance, and
// claimReward no longer reverts when balanceOf is 0 (Cantina's recommendation, which Usual
// reports as fixed in commit b84ef3f2). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/46636-claiming-original-allocation-without-staking-rewards-can-lea.sol";

// Patch verification for AuditVault finding 46636 (Usual UsualSP: claiming the original
// allocation before the rewards loses the rewards).
// The control (the rewards are lost on the original code) is the PoC's own test,
// test/46636-claiming-original-allocation-without-staking-rewards-can-lea_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46636PatchTest is Test {
    uint256 internal constant VESTED = 100 ether;
    uint256 internal constant REWARD = 100 ether;

    /// Same run, patched UsualSP: the reward is snapshotted when the vest is claimed, so
    /// earned() stays 100 after the balance is 0 and the run's check that it was wiped
    /// (require(earnedAfter == 0, "wiped")) reverts. Replaying the same calls as the
    /// vester shows the 100 USUAL is paid instead of being stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        UsualSP stake = e.stake();
        Token usualS = e.usualS();
        Token usualToken = e.usualToken();

        vm.expectRevert(bytes("wiped"));
        e.run();

        // The reverted run left nothing stuck: no USUAL in UsualSP, the vest untouched.
        assertEq(usualToken.balanceOf(address(stake)), 0, "no USUAL stuck");
        assertEq(stake.balanceOf(address(e)), VESTED, "vest still staked");

        // The same sequence the exploit performs, as the vester: fund, vest first, then reward.
        usualToken.mint(address(stake), REWARD);
        vm.startPrank(address(e));
        assertEq(stake.earned(address(e)), REWARD, "owed before");
        stake.claimOriginalAllocation();
        assertEq(stake.balanceOf(address(e)), 0, "staking balance cleared");
        assertEq(stake.earned(address(e)), REWARD, "reward kept after the vest is claimed");
        uint256 paid = stake.claimReward();
        vm.stopPrank();

        assertEq(paid, REWARD, "paid");
        assertEq(usualToken.balanceOf(address(e)), REWARD, "vester got the 100 USUAL");
        assertEq(usualToken.balanceOf(address(stake)), 0, "nothing stuck in UsualSP");
        assertEq(usualS.balanceOf(address(e)), VESTED, "vester got the 100 usualS principal");
        console2.log("USUAL paid after claiming the vest first");
        console2.log(paid);
    }

    /// Honest user flows on the patched UsualSP: either claim order pays the full reward
    /// once, a second claim pays 0, and the vest cannot be claimed twice.
    function test_patched_bothClaimOrdersPayOnce() public {
        // Order 1: reward first, then the vest (the order that already worked).
        (UsualSP a, Token sA, Token uA) = _fresh();
        assertEq(a.claimReward(), REWARD, "reward first");
        a.claimOriginalAllocation();
        assertEq(uA.balanceOf(address(this)), REWARD, "order 1 USUAL");
        assertEq(sA.balanceOf(address(this)), VESTED, "order 1 usualS");
        assertEq(a.claimReward(), 0, "order 1 no second payout");

        // Order 2: the vest first, then the reward (the order that lost everything).
        (UsualSP b, Token sB, Token uB) = _fresh();
        b.claimOriginalAllocation();
        assertEq(b.claimReward(), REWARD, "vest first still pays");
        assertEq(uB.balanceOf(address(this)), REWARD, "order 2 USUAL");
        assertEq(sB.balanceOf(address(this)), VESTED, "order 2 usualS");
        assertEq(uB.balanceOf(address(b)), 0, "order 2 UsualSP empty");
        assertEq(b.claimReward(), 0, "order 2 no second payout");
        assertEq(b.earned(address(this)), 0, "nothing left to earn");

        vm.expectRevert(AlreadyClaimed.selector);
        b.claimOriginalAllocation();

        // Someone with no allocation still cannot claim a vest.
        vm.prank(address(0xBEEF));
        vm.expectRevert(NotAuthorized.selector);
        b.claimOriginalAllocation();
    }

    function _fresh() internal returns (UsualSP stake, Token usualS, Token usualToken) {
        usualS = new Token("sUSUAL");
        usualToken = new Token("USUAL");
        stake = new UsualSP(usualS, usualToken);
        stake.seed(address(this), VESTED, 1e24);
        usualToken.mint(address(stake), REWARD);
    }
}

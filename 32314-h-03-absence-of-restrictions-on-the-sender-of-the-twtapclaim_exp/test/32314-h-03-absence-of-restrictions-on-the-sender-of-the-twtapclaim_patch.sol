// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// - TwTAP.claimRewards(tokenId) authorizes msg.sender (owner or approved) and pays msg.sender,
//   as in Tapioca's deployed twTAP; the caller-chosen `_to` is gone.
// - TapTokenReceiver.claimTwpTapRewards only accepts a claim from the position owner or an
//   account it approved (the check on the claim's sender recommended in Code4rena issue #120).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/32314-h-03-absence-of-restrictions-on-the-sender-of-the-twtapclaim.sol";

// Patch verification for finding 32314 (twTAP.claimRewards does not restrict the caller).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/32314-h-03-absence-of-restrictions-on-the-sender-of-the-twtapclaim_exp.sol.
//
// Run offline: forge test -vv
contract TwTapClaimPatchTest is Test {
    uint256 constant TOKEN_ID = 1;
    uint256 constant REWARD = 1000e18;
    address constant VICTIM = 0x000000000000000000000000000000000000bEEF;

    /// Same attack, patched contracts: the attacker's claim message is rejected, so the
    /// victim's 1,000 TAP stays on the position.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        RewardToken reward = exploit.reward();
        TwTAP twTap = exploit.twTap();

        vm.expectRevert(abi.encodeWithSelector(TwTAP.NotApproved.selector, TOKEN_ID, address(exploit)));
        exploit.run();

        assertEq(reward.balanceOf(address(exploit)), 0, "attacker got no TAP");
        assertEq(exploit.attackerBalance(), 0, "attacker balance not recorded");
        assertEq(reward.balanceOf(address(twTap)), REWARD, "1,000 TAP still escrowed in twTAP");
        assertEq(twTap.claimable(TOKEN_ID)[0], REWARD, "position still owes the victim 1,000 TAP");
        assertEq(reward.balanceOf(VICTIM), 0, "nothing paid yet");
    }

    /// The report's front-run: after the public permit, the attacker calls twTAP directly.
    /// The patched claimRewards checks the caller, who is neither owner nor approved.
    function test_patched_directFrontRunBlocked() public {
        Exploit exploit = new Exploit();
        TwTAP twTap = exploit.twTap();
        TapTokenReceiver receiver = exploit.receiver();
        address attacker = makeAddr("attacker");

        vm.prank(attacker);
        twTap.permit(TOKEN_ID, address(receiver));

        vm.prank(attacker);
        vm.expectRevert(abi.encodeWithSelector(TwTAP.NotApproved.selector, TOKEN_ID, attacker));
        twTap.claimRewards(TOKEN_ID);

        assertEq(twTap.claimable(TOKEN_ID)[0], REWARD, "rewards not claimed into the receiver");
        assertEq(exploit.reward().balanceOf(address(receiver)), 0, "nothing stuck in the receiver");
    }

    /// The owner's own cross-chain claim still works: the owner approves the receiver and
    /// sends the claim message; the receiver claims and forwards the full 1,000 TAP.
    function test_patched_ownerClaimThroughReceiverPays() public {
        Exploit exploit = new Exploit();
        RewardToken reward = exploit.reward();
        TwTAP twTap = exploit.twTap();
        TapTokenReceiver receiver = exploit.receiver();

        vm.prank(VICTIM);
        twTap.permit(TOKEN_ID, address(receiver));
        vm.prank(VICTIM);
        uint256 claimed = receiver.claimTwpTapRewards(TOKEN_ID, VICTIM);

        assertEq(claimed, REWARD, "receiver claimed 1,000 TAP");
        assertEq(reward.balanceOf(VICTIM), REWARD, "victim received 1,000 TAP");
        assertEq(reward.balanceOf(address(receiver)), 0, "receiver forwarded everything");
        assertEq(reward.balanceOf(address(twTap)), 0, "escrow paid out");
        assertEq(twTap.claimable(TOKEN_ID)[0], 0, "position fully claimed");
    }

    /// The owner can also claim directly on twTAP; the rewards go to the owner.
    function test_patched_ownerDirectClaimPays() public {
        Exploit exploit = new Exploit();
        RewardToken reward = exploit.reward();
        TwTAP twTap = exploit.twTap();

        vm.prank(VICTIM);
        uint256[] memory amounts = twTap.claimRewards(TOKEN_ID);

        assertEq(amounts[0], REWARD, "claimRewards returns 1,000 TAP");
        assertEq(reward.balanceOf(VICTIM), REWARD, "owner received 1,000 TAP");
        assertEq(twTap.claimable(TOKEN_ID)[0], 0, "position fully claimed");
    }
}

// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched copy of the PoC contracts. claimReward now requires staked[tokenId],
// matching the shipped Arkouda claimRewards gate that the caller must be the
// staker. ArkoudaFixed, Staker, and Exploit are unchanged.
import "../patch/src/test/56420-staking-is-not-used-to-calculate-arkouda-tokens-to-be-reward.sol";

// Patch verification for finding 56420 (Arkouda rewards ignore stakeCBWC).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56420-staking-is-not-used-to-calculate-arkouda-tokens-to-be-reward_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding56420PatchTest is Test {
    function setUp() public {
        vm.warp(1 + 10 days);
    }

    /// Same attack, patched Arkouda: the unstaked claim reverts, so the holder
    /// is not paid the 100 ARK that 10 days held would otherwise mint.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("not staked"));
        e.run();

        // run() deploys Arkouda, then claimReward(1) reverts, so the whole call
        // rolls back: no mint is recorded.
        assertEq(e.unstakedMint(), 0, "unstaked mint not recorded");
        assertEq(e.stakedMint(), 0, "staked path not reached");
        assertEq(address(e.arkouda()), address(0), "Arkouda deploy rolled back");

        // Same claim against a live patched Arkouda: victim balances stay 0.
        Arkouda a = new Arkouda();
        a.mintNft(address(this), 1, 1);
        vm.expectRevert(bytes("not staked"));
        a.claimReward(1);
        assertEq(a.balanceOf(address(this)), 0, "unstaked holder paid nothing");
        assertEq(a.totalSupply(), 0, "no ARK minted");
        assertEq(a.lastReward(), 0, "reward not written");
        assertFalse(a.staked(1), "token 1 still unstaked");
    }

    /// A holder who stakes still mints 10 days * BASE_REWARD, and an unstaked
    /// claim on the same contract still reverts.
    function test_patched_stakedHolderStillPaid() public {
        Arkouda a = new Arkouda();

        a.mintNft(address(this), 1, 1);
        vm.expectRevert(bytes("not staked"));
        a.claimReward(1);
        assertEq(a.balanceOf(address(this)), 0, "unstaked paid nothing");
        assertEq(a.totalSupply(), 0, "no unstaked mint");

        a.mintNft(address(this), 2, 1);
        a.stakeCBWC(2);
        a.claimReward(2);
        assertEq(a.lastDays(), 10, "ten days held");
        assertEq(a.lastReward(), 100 ether, "staked mint is 100 ARK");
        assertEq(a.balanceOf(address(this)), 100 ether, "staker still paid");
        assertEq(a.totalSupply(), 100 ether, "supply matches the staked mint");
        assertEq(a.stakeCalls(), 1, "one stake");
        assertTrue(a.staked(2), "token 2 remains staked");
    }
}

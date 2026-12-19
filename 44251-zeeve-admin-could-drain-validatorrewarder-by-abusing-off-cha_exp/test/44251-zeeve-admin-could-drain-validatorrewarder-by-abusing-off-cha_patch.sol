// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): releaseLockedTokens
// clears qiRewardEligibilityByNodeId on the failed path, the write BENQI shipped
// after Cyfrin finding 44251. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/44251-zeeve-admin-could-drain-validatorrewarder-by-abusing-off-cha.sol";

// Patch verification for finding 44251 (failed QI registration still pays ValidatorRewarder).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44251-zeeve-admin-could-drain-validatorrewarder-by-abusing-off-cha_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44251PatchTest is Test {
    /// Same attack, patched Ignite: failed release clears eligibility, so run()
    /// reverts on its own check that the node is still reward-eligible.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        QiToken token = e.token();
        ValidatorRewarder rewarder = e.rewarder();
        Ignite ignite = e.ignite();
        Staker staker = e.staker();

        assertEq(token.balanceOf(address(staker)), 1000 ether, "setup: staker holds 1000 QI");
        assertEq(token.balanceOf(address(rewarder)), 1000 ether, "setup: rewarder holds 1000 QI");

        vm.expectRevert(bytes("eligibility cleared"));
        e.run();

        // run() rolled back: the stake was not taken and the rewarder was not paid.
        assertEq(token.balanceOf(address(staker)), 1000 ether, "staker keeps 1000 QI");
        assertEq(token.balanceOf(address(rewarder)), 1000 ether, "rewarder keeps 1000 QI");
        assertEq(token.balanceOf(address(ignite)), 0, "ignite holds no QI");
        assertFalse(ignite.qiRewardEligibilityByNodeId(e.NODE()), "eligibility write rolled back");
        emit log_named_decimal_uint("patched: staker QI", token.balanceOf(address(staker)), 18);
        emit log_named_decimal_uint("patched: rewarder QI", token.balanceOf(address(rewarder)), 18);
        emit log_named_decimal_uint("patched: ignite QI", token.balanceOf(address(ignite)), 18);
    }

    /// A failed registration still refunds the stake, and pays no QI reward.
    function test_patched_failedRegistrationReturnsOnlyStake() public {
        QiToken token = new QiToken();
        ValidatorRewarder rewarder = new ValidatorRewarder(token);
        Ignite ignite = new Ignite(token, rewarder);
        Staker staker = new Staker();
        token.mint(address(staker), 1000 ether);
        token.mint(address(rewarder), 1000 ether);
        bytes32 node = keccak256("NodeID-Superpools1");

        staker.approveAndStake(token, ignite, node, 1000 ether);
        ignite.releaseLockedTokens(node, true);

        assertFalse(ignite.qiRewardEligibilityByNodeId(node), "failed node is not eligible");
        (, , bool failed) = ignite.regs(node);
        assertTrue(failed, "failure is recorded");
        assertEq(token.balanceOf(address(ignite)), 1000 ether, "stake still locked");

        staker.redeem(ignite, node);

        assertEq(token.balanceOf(address(staker)), 1000 ether, "only the stake is returned");
        assertEq(token.balanceOf(address(rewarder)), 1000 ether, "rewarder is untouched");
        assertEq(token.balanceOf(address(ignite)), 0, "ignite paid out the stake");
        emit log_named_decimal_uint("failed redeem: staker QI", token.balanceOf(address(staker)), 18);
        emit log_named_decimal_uint("failed redeem: rewarder QI", token.balanceOf(address(rewarder)), 18);
    }

    /// An eligible registration that is not released as failed still earns the reward.
    function test_patched_eligibleRegistrationStillPaysRewards() public {
        QiToken token = new QiToken();
        ValidatorRewarder rewarder = new ValidatorRewarder(token);
        Ignite ignite = new Ignite(token, rewarder);
        Staker staker = new Staker();
        token.mint(address(staker), 1000 ether);
        token.mint(address(rewarder), 1000 ether);
        bytes32 node = keccak256("honest-node");

        staker.approveAndStake(token, ignite, node, 1000 ether);
        assertTrue(ignite.qiRewardEligibilityByNodeId(node), "honest node stays eligible");

        staker.redeem(ignite, node);

        assertEq(token.balanceOf(address(staker)), 1200 ether, "stake plus 20 percent reward");
        assertEq(token.balanceOf(address(rewarder)), 800 ether, "rewarder paid 200 QI");
        emit log_named_decimal_uint("honest redeem: staker QI", token.balanceOf(address(staker)), 18);
        emit log_named_decimal_uint("honest redeem: rewarder QI", token.balanceOf(address(rewarder)), 18);
    }
}

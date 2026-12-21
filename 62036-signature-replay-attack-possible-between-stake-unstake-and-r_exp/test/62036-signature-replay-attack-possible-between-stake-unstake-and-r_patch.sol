// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SapienRewards.claimReward
// and SapienStakingPreview.stakeDigest hash EIP-712 typed data (RewardClaim / Stake)
// under each contract's own domain, as Sapien shipped in commit 4ba050c. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62036-signature-replay-attack-possible-between-stake-unstake-and-r.sol";

// Patch verification for finding 62036 (stake signature replayed into claimReward).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62036-signature-replay-attack-possible-between-stake-unstake-and-r_exp.sol.
//
// Run offline: cd 62036-signature-replay-attack-possible-between-stake-unstake-and-r_exp && forge test --offline -vv
contract Finding62036PatchTest is Test {
    uint256 internal constant SIGNER_PK = 0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d;
    bytes32 internal constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant REWARD_CLAIM_TYPEHASH =
        keccak256("RewardClaim(address userWallet,uint256 amount,bytes32 orderId)");

    /// Same Exploit, patched hashing: the stake digest is an EIP-712 Stake hash, so it
    /// no longer equals the packed preimage, run() reverts, and the reward pool keeps 1,000.
    /// The baked stake signature is also rejected by claimReward itself.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        SapienRewards rewards = e.rewards();
        SapienStakingPreview staking = e.staking();

        bytes32 stakeDigest = staking.stakeDigest(e.USER(), e.AMOUNT(), e.ORDER());
        bytes32 packed = e.hasher().hashOrder(e.USER(), e.AMOUNT(), e.ORDER());
        assertTrue(stakeDigest != packed, "stake digest is no longer the packed preimage");

        vm.expectRevert(bytes("same preimage"));
        e.run();

        address user = e.USER();
        uint256 amount = e.AMOUNT();
        bytes32 orderId = e.ORDER();
        uint8 v = e.V();
        bytes32 r = e.R();
        bytes32 s = e.S();

        assertEq(token.balanceOf(user), 0, "user still holds 0");
        assertEq(token.balanceOf(address(rewards)), 1000e18, "reward pool keeps 1000");

        vm.expectRevert(bytes("sig"));
        rewards.claimReward(user, amount, orderId, v, r, s);

        assertEq(token.balanceOf(user), 0, "stake signature paid 0");
        assertEq(token.balanceOf(address(rewards)), 1000e18, "pool still holds 1000");
    }

    /// Honest reward claim: a signature over the patched RewardClaim digest pays 1,000.
    /// A signature over the Stake digest is not accepted by claimReward.
    function test_patched_claimRewardStillPaysSignedReward() public {
        RewardToken token = new RewardToken();
        OrderHash hasher = new OrderHash();
        address signer = vm.addr(SIGNER_PK);
        SapienRewards rewards = new SapienRewards(token, signer, hasher);
        SapienStakingPreview staking = new SapienStakingPreview(hasher);
        token.mint(address(rewards), 1000e18);

        address user = 0x1111111111111111111111111111111111111111;
        uint256 amount = 1000e18;
        bytes32 orderId = 0x4f524445525f313030305f310000000000000000000000000000000000000000;

        bytes32 rewardDigest = _rewardDigest(address(rewards), user, amount, orderId);
        bytes32 stakeDigest = staking.stakeDigest(user, amount, orderId);
        assertTrue(rewardDigest != stakeDigest, "reward and stake digests differ");

        (uint8 sv, bytes32 sr, bytes32 ss) = vm.sign(SIGNER_PK, stakeDigest);
        vm.expectRevert(bytes("sig"));
        rewards.claimReward(user, amount, orderId, sv, sr, ss);
        assertEq(token.balanceOf(user), 0, "stake-typed signature paid 0");
        assertEq(token.balanceOf(address(rewards)), 1000e18, "pool kept 1000");

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_PK, rewardDigest);
        rewards.claimReward(user, amount, orderId, v, r, s);
        assertEq(token.balanceOf(user), 1000e18, "honest claim paid 1000");
        assertEq(token.balanceOf(address(rewards)), 0, "pool paid out");
    }

    function _rewardDigest(address verifying, address user, uint256 amount, bytes32 orderId)
        internal
        view
        returns (bytes32)
    {
        bytes32 domainSeparator = keccak256(
            abi.encode(EIP712_DOMAIN_TYPEHASH, keccak256("SapienRewards"), keccak256("1"), block.chainid, verifying)
        );
        bytes32 structHash = keccak256(abi.encode(REWARD_CLAIM_TYPEHASH, user, amount, orderId));
        return keccak256(abi.encodePacked("\x19\x01", domainSeparator, structHash));
    }
}

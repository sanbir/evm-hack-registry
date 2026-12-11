// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NFTStaking._stakeNFTs hashes
// address(this) together with the sender, token ids and rarity indexes, as Pashov's H-01
// recommends. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/63684-h-01-cross-contract-signature-replay-allows-users-to-inflate.sol";

// Patch verification for finding 63684 (cross-contract signature replay in NFTStaking).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63684-h-01-cross-contract-signature-replay-allows-users-to-inflate_exp.sol.
//
// Run offline: forge test --offline -vv
contract CrossContractSignatureReplayPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant SIGNER_PK = 1; // the Exploit's baked signer 0x7E5F…Bdf
    uint256 internal constant TOKEN_ID = 100;
    uint256 internal constant LEGENDARY_INDEX = 3; // weight 100
    uint256 internal constant COMMON_INDEX = 0; // weight 1

    /// Same Exploit, same calls, patched NFTStaking. Its baked signature covers only
    /// (sender, tokenIds, indexes), the unbound digest. Under the patched scheme no staking
    /// contract accepts it, so run() reverts on the first stake and nothing is credited or paid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken reward = e.reward();
        NFTStaking stakingA = e.stakingA();
        NFTStaking stakingB = e.stakingB();

        vm.expectRevert(bytes("invalid signature"));
        e.run();

        assertEq(stakingB.stakedWeight(TOKEN_ID), 0, "B: no weight credited");
        assertEq(stakingA.stakedWeight(TOKEN_ID), 0, "A: no weight credited");
        assertEq(reward.balanceOf(ATTACKER), 0, "attacker got no REWARD-HYBUX");
        assertEq(reward.balanceOf(address(stakingB)), 1_000_000 ether, "B reward pool intact");
        assertEq(reward.balanceOf(address(stakingA)), 1_000_000 ether, "A reward pool intact");
    }

    /// The replay itself, with a signature produced the patched way: the signer authorizes
    /// the legendary weight for deployment A (its address is in the hash). A accepts it;
    /// the same bytes replayed on deployment B revert, so the common NFT earns nothing extra.
    function test_patched_signatureForAReplayedOnBReverts() public {
        (MiniToken reward, MockERC721 worlds, MockERC721 grayboys, NFTStaking stakingA, NFTStaking stakingB) = _deploy();
        worlds.mint(address(this), TOKEN_ID);
        grayboys.mint(address(this), TOKEN_ID);
        worlds.setApprovalForAll(address(stakingA), true);
        grayboys.setApprovalForAll(address(stakingB), true);

        uint256[] memory tokenIds = _one(TOKEN_ID);
        uint256[] memory legendaryIdx = _one(LEGENDARY_INDEX);
        bytes memory sigForA = _sign(ATTACKER, tokenIds, legendaryIdx, address(stakingA));

        stakingA.stakeNFTs(ATTACKER, tokenIds, legendaryIdx, sigForA);
        assertEq(stakingA.stakedWeight(TOKEN_ID), 100, "A: legendary weight recorded");

        vm.expectRevert(bytes("invalid signature"));
        stakingB.stakeNFTs(ATTACKER, tokenIds, legendaryIdx, sigForA);

        assertEq(stakingB.stakedWeight(TOKEN_ID), 0, "B: replay credited nothing");
        assertEq(grayboys.ownerOf(TOKEN_ID), address(this), "B: common NFT not taken");
        vm.expectRevert(bytes("not staked"));
        stakingB.claim(TOKEN_ID);
        assertEq(reward.balanceOf(ATTACKER), 0, "no inflated reward");
        assertEq(reward.balanceOf(address(stakingB)), 1_000_000 ether, "B reward pool intact");
    }

    /// Honest flow on the patched contract: a signature the signer issues for deployment B
    /// (common weight) stakes the NFT and the claim pays the weight-1 reward of 1,000.
    function test_patched_honestStakeAndClaimWork() public {
        (MiniToken reward,, MockERC721 grayboys,, NFTStaking stakingB) = _deploy();
        grayboys.mint(address(this), TOKEN_ID);
        grayboys.setApprovalForAll(address(stakingB), true);

        uint256[] memory tokenIds = _one(TOKEN_ID);
        uint256[] memory commonIdx = _one(COMMON_INDEX);
        bytes memory sigForB = _sign(ATTACKER, tokenIds, commonIdx, address(stakingB));

        stakingB.stakeNFTs(ATTACKER, tokenIds, commonIdx, sigForB);
        assertEq(grayboys.ownerOf(TOKEN_ID), address(stakingB), "NFT held by staking");
        assertEq(stakingB.stakerOf(TOKEN_ID), ATTACKER, "staker recorded");
        assertEq(stakingB.stakedWeight(TOKEN_ID), 1, "common weight recorded");

        assertEq(stakingB.claim(TOKEN_ID), 1_000 ether, "weight-1 reward claimed");
        assertEq(reward.balanceOf(ATTACKER), 1_000 ether, "staker paid 1,000 REWARD-HYBUX");
    }

    function _deploy()
        internal
        returns (MiniToken reward, MockERC721 worlds, MockERC721 grayboys, NFTStaking stakingA, NFTStaking stakingB)
    {
        uint256[] memory weights = new uint256[](4);
        weights[0] = 1;
        weights[1] = 5;
        weights[2] = 20;
        weights[3] = 100;
        address signer = vm.addr(SIGNER_PK);

        reward = new MiniToken("HYBUX Reward", "REWARD-HYBUX");
        worlds = new MockERC721("Worlds", "WRLD");
        grayboys = new MockERC721("Grayboys", "GRAY");
        stakingA = new NFTStaking(signer, address(worlds), address(reward), weights);
        stakingB = new NFTStaking(signer, address(grayboys), address(reward), weights);
        reward.mint(address(stakingA), 1_000_000 ether);
        reward.mint(address(stakingB), 1_000_000 ether);
    }

    function _one(uint256 x) internal pure returns (uint256[] memory a) {
        a = new uint256[](1);
        a[0] = x;
    }

    /// Sign the way the patched contract verifies: the staking contract's address is hashed in.
    function _sign(address sender, uint256[] memory tokenIds, uint256[] memory idx, address staking)
        internal
        pure
        returns (bytes memory)
    {
        bytes32 hash = keccak256(abi.encode(sender, tokenIds, idx, staking));
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", hash));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_PK, digest);
        return abi.encodePacked(r, s, v);
    }
}

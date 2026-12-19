// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched PhiFactory: signatureClaim binds the chain id it used to discard and
// reverts unless it equals block.chainid. The Exploit and its precomputed
// chain-999 signature are unchanged.
import "../patch/src/test/41087-h-01-signature-replay-in-signatureclaim-results-in-unauthori.sol";

// Patch verification for finding 41087 (H-01, signature replay in signatureClaim).
// The control (the same attack succeeds on the original code) is the PoC's own
// test file. Both define PhiFactory, so they stay in separate compilation units.
//
// Run offline from this folder: forge test --offline -vv
contract PhiSignatureReplayChainIdPatchTest is Test {
    uint256 constant SIGNER_PK = 0xA11CE;

    function _sign(uint256 pk, bytes memory encodeData) internal pure returns (bytes memory) {
        bytes32 digest = keccak256(encodeData);
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, ethSigned);
        return abi.encodePacked(r, s, v);
    }

    /// Same attack, patched factory: the signature is for chain 999 and this
    /// chain is 1, so signatureClaim reverts and nothing is minted or paid.
    function test_patched_exploitBlocked() public {
        vm.chainId(1);
        Exploit e = new Exploit();
        MockArt1155 art = e.art();
        MockRewardToken rewardToken = e.rewardToken();
        PhiFactory factory = e.factory();

        assertEq(rewardToken.balanceOf(address(factory)), 1000, "pool seeded");
        assertEq(art.balanceOf(e.PARTICIPANT(), 1), 0, "no art yet");
        assertEq(rewardToken.balanceOf(e.VERIFIER()), 0, "verifier unpaid before");

        vm.expectRevert(bytes("wrong chain"));
        e.run();

        assertEq(art.balanceOf(e.PARTICIPANT(), 1), 0, "no art minted");
        assertEq(rewardToken.balanceOf(e.VERIFIER()), 0, "verifier still unpaid");
        assertEq(rewardToken.balanceOf(address(factory)), 1000, "pool keeps 1000");
        assertFalse(factory.claimed(1), "art not marked claimed");
    }

    /// A signature bound to this chain still claims: one art token to the
    /// participant and 100 reward units to the verifier, taken from the pool.
    function test_patched_sameChainSignatureStillClaims() public {
        vm.chainId(1);
        MockArt1155 art = new MockArt1155();
        MockRewardToken rewardToken = new MockRewardToken();
        address signer = vm.addr(SIGNER_PK);
        PhiFactory factory = new PhiFactory(signer, art, rewardToken);
        rewardToken.mint(address(factory), 1000);

        address participant = makeAddr("participant");
        address verifier = makeAddr("verifier");

        bytes memory encodeData = abi.encode(
            uint256(2_000_000_000), participant, address(0), verifier, uint256(11), block.chainid, bytes32("y")
        );
        bytes memory sig = _sign(SIGNER_PK, encodeData);

        factory.signatureClaim(sig, encodeData, 1, 1);

        assertEq(art.balanceOf(participant, 1), 1, "art minted");
        assertEq(rewardToken.balanceOf(verifier), 100, "verifier paid 100");
        assertEq(rewardToken.balanceOf(address(factory)), 900, "pool left at 900");
        assertTrue(factory.claimed(11), "art marked claimed");

        vm.expectRevert(bytes("already claimed"));
        factory.signatureClaim(sig, encodeData, 1, 1);
        assertEq(art.balanceOf(participant, 1), 1, "second call did not mint again");
        assertEq(rewardToken.balanceOf(address(factory)), 900, "second call did not pay again");
    }
}

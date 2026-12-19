// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched PhiFactory2 (patch/fix.diff): createArt recovers the signer from
// keccak256(abi.encode(signedData_, msg.sender, nonce)). The Exploit below is the
// original attack, unchanged.
import "../patch/src/test/41088-h-02-signature-replay-in-createart-allows-to-impersonate-art.sol";

// Patch verification for finding 41088 (H-02, signature replay in createArt).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/41088-h-02-signature-replay-in-createart-allows-to-impersonate-art_exp.sol.
//
// Run offline:
// forge test --offline -vv
contract PhiCreateArtSignatureReplayPatchTest is Test {
    uint256 constant SIGNER_PK = 0xA11CE;

    function _signBound(uint256 pk, bytes memory signedData, address submitter, uint256 nonce)
        internal
        pure
        returns (bytes memory)
    {
        bytes32 digest = keccak256(abi.encode(signedData, submitter, nonce));
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, ethSigned);
        return abi.encodePacked(r, s, v);
    }

    /// Same attack, patched factory: the replayed signature does not bind the caller,
    /// so createArt reverts and neither the receiver slot nor the royalty pool moves.
    function test_patched_exploitBlocked() public {
        vm.chainId(1);
        Exploit e = new Exploit();
        PhiFactory2 factory = e.factory();
        MockRewardToken rewardToken = e.rewardToken();

        uint256 poolBefore = rewardToken.balanceOf(address(factory));
        assertEq(poolBefore, 1000, "setup: royalty pool");

        vm.expectRevert(bytes("AddressNotSigned"));
        e.run();

        bytes32 uriHash = keccak256(bytes("sample-art-id"));
        assertEq(factory.artByUriHash(uriHash), address(0), "no art created");
        assertEq(rewardToken.balanceOf(e.ATTACKER()), 0, "attacker received nothing");
        assertEq(rewardToken.balanceOf(e.LEGIT_RECEIVER()), 0, "legitimate receiver received nothing");
        assertEq(rewardToken.balanceOf(address(factory)), poolBefore, "royalty pool untouched");
        emit log_named_uint("pool still", rewardToken.balanceOf(address(factory)));
    }

    /// An authorized submitter still creates art and is the one paid. A different
    /// account cannot reuse that signature, and the submitter cannot replay it.
    function test_patched_authorizedSubmitterIsPaid() public {
        MockRewardToken rewardToken = new MockRewardToken();
        PhiFactory2 factory = new PhiFactory2(vm.addr(SIGNER_PK), rewardToken);
        rewardToken.mint(address(factory), 1000);

        address legit = makeAddr("legitSubmitter");
        address legitReceiver = makeAddr("legitReceiver");
        address attacker = makeAddr("attacker");
        bytes memory signedData = abi.encode(uint256(2_000_000_000), "bound-art", keccak256("SIGNATURE"));
        bytes memory sig = _signBound(SIGNER_PK, signedData, legit, 0);
        PhiFactory2.CreateConfig memory cfg =
            PhiFactory2.CreateConfig({ artist: makeAddr("artist"), receiver: legitReceiver, royaltyBPS: 500 });

        vm.prank(attacker);
        vm.expectRevert(bytes("AddressNotSigned"));
        factory.createArt(
            signedData, sig, PhiFactory2.CreateConfig({ artist: cfg.artist, receiver: attacker, royaltyBPS: 500 })
        );
        assertEq(factory.artByUriHash(keccak256(bytes("bound-art"))), address(0), "frontrun created nothing");

        vm.prank(legit);
        address artAddr = factory.createArt(signedData, sig, cfg);
        (, address receiver,) = factory.artData(artAddr);
        assertEq(receiver, legitReceiver, "legitimate receiver stored");

        vm.prank(attacker);
        factory.claimRoyalty(artAddr);
        assertEq(rewardToken.balanceOf(legitReceiver), 100, "legitimate receiver paid 100");
        assertEq(rewardToken.balanceOf(attacker), 0, "attacker paid nothing");
        assertEq(rewardToken.balanceOf(address(factory)), 900, "pool left 900");
        emit log_named_uint("legit paid", rewardToken.balanceOf(legitReceiver));

        vm.prank(legit);
        vm.expectRevert(bytes("AddressNotSigned"));
        factory.createArt(signedData, sig, cfg);
        (, receiver,) = factory.artData(artAddr);
        assertEq(receiver, legitReceiver, "replay did not replace the receiver");
    }
}

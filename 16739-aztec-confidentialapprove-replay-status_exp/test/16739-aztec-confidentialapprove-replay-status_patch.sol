// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity >=0.5.0 <0.6.0;

// The PATCHED copy of the PoC's contracts (patch/fix.diff): ZkAssetBase.confidentialApprove
// records every signed approval it accepts in `signatureLog` and rejects a second use with
// "signature has already been used" (AZTEC fix commit e730bde0, keyed by the signed EIP-712
// digest). Everything else, including the Exploit and its hard-coded owner signatures, is
// byte-for-byte the vulnerable file.
import "../patch/src/test/16739-aztec-confidentialapprove-replay-status.sol";

// The synthetic files are solc 0.5 (the audited AZTEC code), so this test uses the Foundry
// cheatcodes directly instead of forge-std (which needs >= 0.6.2).
interface Vm16739 {
    function prank(address) external;
    function expectRevert(bytes calldata) external;
    function sign(uint256, bytes32) external returns (uint8, bytes32, bytes32);
    function addr(uint256) external returns (address);
    function deployCode(string calldata, bytes calldata) external returns (address);
}

interface IApprove16739 {
    function EIP712_DOMAIN_HASH() external view returns (bytes32);
    function confidentialApprove(bytes32, address, bool, bytes calldata) external;
    function confidentialApproved(bytes32, address) external view returns (bool);
}

// Patch verification for finding 16739 (confidentialApprove signature replay).
// The control (the replay restores a revoked approval on the original code) is the PoC's own
// test, test/16739-aztec-confidentialapprove-replay-status_exp.sol; it still passes.
//
// Run: cd 16739-aztec-confidentialapprove-replay-status_exp && forge test --offline -vv
contract ConfidentialApprovePatchTest {
    Vm16739 private constant vm = Vm16739(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    // The Playground's attacker; its first CREATE is the Exploit, whose own CREATEs place the
    // patched ZkAssetBase at the address the Exploit's hard-coded signatures were made for.
    address private constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address private constant ASSET = 0x5F3Afa681bcca1Ad2F1bE81e10B9e1Cb754DC3C4;
    // Well-known test key #0 (0xf39F…2266): the note owner the Exploit's signatures belong to.
    uint256 private constant OWNER_KEY = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;
    address private constant OWNER = 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266;
    address private constant SPENDER = 0x000000000000000000000000000000000000bEEF;
    address private constant RELAYER = 0x000000000000000000000000000000000000cafE;
    bytes32 private constant NOTE_HASH = 0x260549c86c722d0493d1e3a0c8e642ee4665ab783003eed2d53b015470ffa1eb;
    uint256 private constant SECP256K1_N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;

    function _assert(bool ok, string memory why) internal pure {
        require(ok, why);
    }

    function _sign(IApprove16739 asset, address spender, bool status)
        internal returns (uint8 v, bytes32 r, bytes32 s)
    {
        bytes32 typeHash = keccak256("NoteSignature(bytes32 noteHash,address spender,bool spenderApproval)");
        bytes32 structHash = keccak256(abi.encode(typeHash, NOTE_HASH, spender, status));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", asset.EIP712_DOMAIN_HASH(), structHash));
        (v, r, s) = vm.sign(OWNER_KEY, digest);
    }

    function _sig(IApprove16739 asset, address spender, bool status) internal returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = _sign(asset, spender, status);
        return abi.encodePacked(r, s, v);
    }

    // The same owner approval re-encoded so its bytes differ but it still recovers to the owner:
    // the high-s twin (r, n - s, v ^ 1). ecrecover accepts it and recoverSignature does not
    // restrict s.
    function _malleated(IApprove16739 asset, address spender, bool status) internal returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = _sign(asset, spender, status);
        return abi.encodePacked(r, bytes32(SECP256K1_N - uint256(s)), uint8(v == 27 ? 28 : 27));
    }

    function _deployExploit() internal returns (Exploit exploit, IApprove16739 asset) {
        vm.prank(ATTACKER);
        exploit = new Exploit();
        asset = IApprove16739(address(exploit.asset()));
        _assert(address(asset) == ASSET, "setup: asset not at the Playground address");
        _assert(exploit.ace().configuredOwner() == OWNER, "setup: note owner");
    }

    // Relay a signed approval as a third party. The signature is evaluated by the caller before
    // the prank, so the prank (and expectRevert) apply to confidentialApprove itself.
    function _relay(IApprove16739 asset, address spender, bool status, bytes memory sig) internal {
        vm.prank(RELAYER);
        asset.confidentialApprove(NOTE_HASH, spender, status, sig);
    }

    function _relayExpectReplayRevert(IApprove16739 asset, address spender, bool status, bytes memory sig)
        internal
    {
        vm.prank(RELAYER);
        vm.expectRevert(bytes("signature has already been used"));
        asset.confidentialApprove(NOTE_HASH, spender, status, sig);
    }

    /// Same attack, patched ZkAssetBase: the grant and the revocation go through, the replay of
    /// the old approval reverts, and the whole run() is rolled back. The spender never ends up
    /// approved after the owner's revocation.
    function test_patched_exploitBlocked() public {
        (Exploit exploit, IApprove16739 asset) = _deployExploit();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("signature has already been used"));
        exploit.run();
        _assert(!exploit.approvedAfterReplay(), "exploit recorded a restored approval");
        _assert(!asset.confidentialApproved(NOTE_HASH, SPENDER), "spender approved");

        // The same three steps one by one, with the owner's signatures (deterministic, so the
        // same bytes the Exploit hard-codes): the revocation now sticks.
        bytes memory approveSig = _sig(asset, SPENDER, true);
        bytes memory revokeSig = _sig(asset, SPENDER, false);
        _relay(asset, SPENDER, true, approveSig);
        _assert(asset.confidentialApproved(NOTE_HASH, SPENDER), "grant failed");
        _relay(asset, SPENDER, false, revokeSig);
        _assert(!asset.confidentialApproved(NOTE_HASH, SPENDER), "revoke failed");

        _relayExpectReplayRevert(asset, SPENDER, true, approveSig);
        _assert(!asset.confidentialApproved(NOTE_HASH, SPENDER), "revocation was undone by the replay");
    }

    /// The replay cannot be smuggled past the log by re-encoding the old approval: the high-s
    /// twin and the 96-byte form both map to the same signed digest and are rejected too.
    function test_patched_reencodedReplayBlocked() public {
        (, IApprove16739 asset) = _deployExploit();
        bytes memory approveSig = _sig(asset, SPENDER, true);
        bytes memory highS = _malleated(asset, SPENDER, true);
        bytes memory padded = abi.encodePacked(approveSig, new bytes(31));
        _relay(asset, SPENDER, true, approveSig);
        _relay(asset, SPENDER, false, _sig(asset, SPENDER, false));

        _relayExpectReplayRevert(asset, SPENDER, true, highS);
        _relayExpectReplayRevert(asset, SPENDER, true, padded);
        _assert(!asset.confidentialApproved(NOTE_HASH, SPENDER), "revocation was undone");
    }

    /// Honest flows still work on the patched contract: relayed signed grants and revocations,
    /// approvals for another spender, and the owner approving directly (empty signature, which
    /// is never logged) as often as it likes. Non-owners still cannot approve.
    function test_patched_approvalFlowsStillWork() public {
        (, IApprove16739 asset) = _deployExploit();
        address other = address(0xD00D);

        _relay(asset, SPENDER, true, _sig(asset, SPENDER, true));
        _assert(asset.confidentialApproved(NOTE_HASH, SPENDER), "signed grant");
        _relay(asset, other, true, _sig(asset, other, true));
        _assert(asset.confidentialApproved(NOTE_HASH, other), "signed grant, second spender");
        _relay(asset, SPENDER, false, _sig(asset, SPENDER, false));
        _assert(!asset.confidentialApproved(NOTE_HASH, SPENDER), "signed revoke");
        _assert(asset.confidentialApproved(NOTE_HASH, other), "other spender unaffected");

        // The owner re-grants and revokes directly, twice: empty signatures are not consumed.
        vm.prank(OWNER);
        asset.confidentialApprove(NOTE_HASH, SPENDER, true, "");
        _assert(asset.confidentialApproved(NOTE_HASH, SPENDER), "direct re-grant");
        vm.prank(OWNER);
        asset.confidentialApprove(NOTE_HASH, SPENDER, false, "");
        _assert(!asset.confidentialApproved(NOTE_HASH, SPENDER), "direct revoke");
        vm.prank(OWNER);
        asset.confidentialApprove(NOTE_HASH, SPENDER, true, "");
        _assert(asset.confidentialApproved(NOTE_HASH, SPENDER), "second direct re-grant");

        vm.prank(RELAYER);
        vm.expectRevert(bytes("the note owner did not sign this message"));
        asset.confidentialApprove(NOTE_HASH, other, false, "");
        _assert(asset.confidentialApproved(NOTE_HASH, other), "non-owner revoked");
    }

    /// Why the log is keyed by the signed digest: the fix AZTEC shipped (src/ERC1724/base/
    /// ZkAssetBaseFixed.sol, keyed by keccak256(signature)) stops the exact replay, but the
    /// high-s twin of the same approval has different bytes, passes the log and restores the
    /// revoked approval.
    function test_shippedFix_malleatedReplayBypassesLog() public {
        ACE ace = new ACE();
        ace.setConfiguredOwner(OWNER);
        IApprove16739 shipped = IApprove16739(vm.deployCode(
            "ZkAssetBaseFixed.sol:ZkAssetBaseFixed", abi.encode(address(ace), address(0), uint256(1), false)));
        bytes memory approveSig = _sig(shipped, SPENDER, true);
        bytes memory highS = _malleated(shipped, SPENDER, true);

        _relay(shipped, SPENDER, true, approveSig);
        _relay(shipped, SPENDER, false, _sig(shipped, SPENDER, false));
        _assert(!shipped.confidentialApproved(NOTE_HASH, SPENDER), "revoke failed");
        _relayExpectReplayRevert(shipped, SPENDER, true, approveSig);

        _relay(shipped, SPENDER, true, highS);
        _assert(shipped.confidentialApproved(NOTE_HASH, SPENDER), "high-s replay should pass the shipped log");
    }
}

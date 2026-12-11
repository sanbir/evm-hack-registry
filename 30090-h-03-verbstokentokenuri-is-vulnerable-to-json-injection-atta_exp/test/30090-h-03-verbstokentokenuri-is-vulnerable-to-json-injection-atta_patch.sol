// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "../patch/src/test/30090-h-03-verbstokentokenuri-is-vulnerable-to-json-injection-atta.sol";

/// @notice Patch test for Code4rena 2023-12 Revolution Protocol H-03 (#30090).
///         The patched Descriptor escapes `"` and `\` in every field before
///         concatenating the tokenURI JSON (Revolution's shipped fix).
///         Control: the PoC's own test_exploit (original code) still passes.
contract JsonInjectionPatchTest is Test {
    string constant REAL_IMAGE = "ipfs://realMonaLisa";
    string constant FAKE_IMAGE = "ipfs://fakeMonaLisa";
    string constant PAYLOAD = '", "image": "ipfs://fakeMonaLisa';

    /// Same attack (same Exploit contract, same run()) against the patched code:
    /// the minted NFT's JSON has exactly one "image" key, the approved one.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        exploit.run();

        CultureIndex ci = exploit.cultureIndex();
        Descriptor desc = exploit.descriptor();
        VerbsToken vt = exploit.verbsToken();
        uint256 pieceId = exploit.pieceId();
        uint256 tokenId = exploit.tokenId();

        // The stored piece is unchanged: the payload is still in animationUrl.
        (string memory nm, string memory de, string memory img, string memory an) = ci.pieceMetadata(pieceId);
        assertEq(img, REAL_IMAGE, "stored image");
        assertEq(an, PAYLOAD, "stored animationUrl");

        string memory rawJson = desc.buildJSON(nm, de, img, an);
        string memory expected =
            '{"name":"Mona Lisa", "description":"A renowned painting by Leonardo da Vinci", "image": "ipfs://realMonaLisa", "animation_url": "\\", \\"image\\": \\"ipfs://fakeMonaLisa"}';
        assertEq(rawJson, expected, "escaped JSON");
        console2.log("patched raw JSON:", rawJson);

        // No injected key: the only `"image": "` key is the approved one.
        assertFalse(_contains(bytes(rawJson), bytes('"image": "ipfs://fakeMonaLisa')), "fake image key injected");
        assertEq(_count(bytes(rawJson), bytes('"image": "')), 1, "exactly one image key");

        // A JSON parser (forge's serde_json) reads the approved image, and the
        // payload comes back as the literal animation_url string.
        assertEq(vm.parseJsonString(rawJson, ".image"), REAL_IMAGE, "parsed image");
        assertEq(vm.parseJsonString(rawJson, ".animation_url"), PAYLOAD, "parsed animation_url");

        // tokenURI() serves exactly this JSON, base64-encoded.
        assertEq(
            vt.tokenURI(tokenId),
            string(abi.encodePacked("data:application/json;base64,", Base64.encode(bytes(expected)))),
            "tokenURI"
        );
    }

    /// Honest piece: escape() is the identity without quotes/backslashes, so the
    /// tokenURI JSON is byte-for-byte what the unpatched Descriptor produced.
    function test_patched_honestPieceUnchanged() public {
        (CultureIndex ci, Descriptor desc, VerbsToken vt) = _deploy();
        uint256 tokenId = _submitAndMint(ci, vt, "Honest Piece", "Nothing malicious here", "ipfs://honestImage", "ipfs://honestAnimation");

        (string memory nm, string memory de, string memory img, string memory an) = ci.pieceMetadata(0);
        string memory rawJson = desc.buildJSON(nm, de, img, an);
        string memory expected =
            '{"name":"Honest Piece", "description":"Nothing malicious here", "image": "ipfs://honestImage", "animation_url": "ipfs://honestAnimation"}';
        assertEq(rawJson, expected, "honest JSON unchanged");
        assertEq(vm.parseJsonString(rawJson, ".image"), "ipfs://honestImage");
        assertEq(
            vt.tokenURI(tokenId),
            string(abi.encodePacked("data:application/json;base64,", Base64.encode(bytes(expected))))
        );
    }

    /// Legitimate quotes and backslashes in a title/description are kept and
    /// round-trip through a JSON parser as the original text.
    function test_patched_quotesInTextRoundTrip() public {
        (CultureIndex ci, Descriptor desc,) = _deploy();
        string memory name = 'The "Kiss"';
        string memory description = 'Klimt, oil on canvas \\ gold leaf, "1908"';
        ci.createPiece(_meta(name, description, "ipfs://kiss", ""), _creators());

        (string memory nm, string memory de, string memory img, string memory an) = ci.pieceMetadata(0);
        string memory rawJson = desc.buildJSON(nm, de, img, an);
        assertEq(vm.parseJsonString(rawJson, ".name"), name, "name round-trips");
        assertEq(vm.parseJsonString(rawJson, ".description"), description, "description round-trips");
        assertEq(vm.parseJsonString(rawJson, ".image"), "ipfs://kiss", "image");
        assertEq(vm.parseJsonString(rawJson, ".animation_url"), "", "animation_url");
    }

    function _deploy() internal returns (CultureIndex ci, Descriptor desc, VerbsToken vt) {
        ci = new CultureIndex();
        desc = new Descriptor();
        vt = new VerbsToken(address(ci), address(desc));
    }

    function _submitAndMint(
        CultureIndex ci,
        VerbsToken vt,
        string memory name,
        string memory description,
        string memory image,
        string memory animationUrl
    ) internal returns (uint256) {
        uint256 pieceId = ci.createPiece(_meta(name, description, image, animationUrl), _creators());
        ci.vote(pieceId);
        return vt.mint();
    }

    function _meta(string memory name, string memory description, string memory image, string memory animationUrl)
        internal
        pure
        returns (ArtPieceMetadata memory)
    {
        return ArtPieceMetadata({name: name, description: description, image: image, text: "", animationUrl: animationUrl});
    }

    function _creators() internal view returns (CreatorBps[] memory creators) {
        creators = new CreatorBps[](1);
        creators[0] = CreatorBps({creator: address(this), bps: 10_000});
    }

    function _count(bytes memory haystack, bytes memory needle) internal pure returns (uint256 n) {
        if (needle.length == 0 || haystack.length < needle.length) return 0;
        for (uint256 i = 0; i <= haystack.length - needle.length; i++) {
            bool found = true;
            for (uint256 j = 0; j < needle.length; j++) {
                if (haystack[i + j] != needle[j]) {
                    found = false;
                    break;
                }
            }
            if (found) n++;
        }
    }

    function _contains(bytes memory haystack, bytes memory needle) internal pure returns (bool) {
        return _count(haystack, needle) > 0;
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Bridge._getPayload reads the
// NFT metadata from the collection on the current chain (the wrap when bridging a wrap),
// as Cantina recommends. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/46493-permanent-failure-to-bridge-wrapped-erc721-using-bridgesende.sol";

// Patch verification for finding 46493 (wrapped ERC721 can never be bridged back).
// The control (the reverse bridge always reverts on the original code) is the PoC's own
// test, test/46493-permanent-failure-to-bridge-wrapped-erc721-using-bridgesende_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46493PatchTest is Test {
    /// Same run, patched Bridge: the reverse bridge of the wrap no longer reverts, so the
    /// PoC's check that it must fail is what reverts. Then the same call from the same
    /// holder goes through: the bridge takes custody of the wrap.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Bridge bridge = e.bridge();
        WERC721 wrap = e.wrappedNft();
        MockERC721 origin = e.originNft();

        vm.expectRevert(bytes("wrap bridge should revert"));
        e.run();

        // The setup the run starts from: origin #2 locked, wrap #2 held by the user,
        // and the wrap's origin pointer is codeless on this chain.
        assertTrue(bridge.isLocked(address(origin), 2), "origin locked by the outbound bridge");
        assertEq(wrap.ownerOf(2), address(e), "user holds the wrap");
        assertEq(e.ORIGIN_ON_DEST().code.length, 0, "origin codeless here");

        // The reverse bridge the vulnerable code always rejected now succeeds.
        uint256[] memory ids = new uint256[](1);
        ids[0] = 2;
        vm.expectCall(address(wrap), abi.encodeCall(IERC721Metadata.tokenURI, (2)));
        vm.prank(address(e));
        bridge.sendERC721UsingNative{value: 0}(1, address(wrap), ids);

        assertTrue(bridge.lastSendSucceeded(), "send succeeded");
        assertEq(wrap.ownerOf(2), address(bridge), "bridge took custody of the wrap");
    }

    /// Bridging an origin collection still reads its own metadata and takes custody, and an
    /// honest holder of a wrap whose origin is codeless here can bridge it back.
    function test_patched_originAndWrapBridgeWork() public {
        Bridge bridge = new Bridge();

        // Origin collection (not a registered wrap): metadata from the collection itself.
        MockERC721 origin = new MockERC721();
        origin.mint(address(this), 1, "ipfs://1");
        origin.setApprovalForAll(address(bridge), true);
        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        vm.expectCall(address(origin), abi.encodeCall(IERC721Metadata.tokenURI, (1)));
        bridge.sendERC721UsingNative{value: 0}(137, address(origin), ids);
        assertTrue(bridge.lastSendSucceeded(), "origin send");
        assertEq(origin.ownerOf(1), address(bridge), "origin in custody");

        // Wrap of a collection that only exists on another chain.
        address codelessOrigin = address(0xe0dBab467aaea6B2e33EbaD8fdAe07235242D566);
        WERC721 wrap = new WERC721(codelessOrigin, 1, "TestNFT", "TNFT");
        bridge.registerWrapper(address(wrap));
        address holder = address(0xA11CE);
        wrap.mint(holder, 7, "ipfs://wrap/7");
        wrap.mint(holder, 8, "ipfs://wrap/8");
        vm.prank(holder);
        wrap.setApprovalForAll(address(bridge), true);

        uint256[] memory wids = new uint256[](2);
        wids[0] = 7;
        wids[1] = 8;
        vm.expectCall(address(wrap), abi.encodeCall(IERC721Metadata.name, ()));
        vm.expectCall(address(wrap), abi.encodeCall(IERC721Metadata.tokenURI, (8)));
        vm.prank(holder);
        bridge.sendERC721UsingNative{value: 0}(1, address(wrap), wids);
        assertTrue(bridge.lastSendSucceeded(), "wrap send");
        assertEq(wrap.ownerOf(7), address(bridge), "wrap 7 in custody");
        assertEq(wrap.ownerOf(8), address(bridge), "wrap 8 in custody");

        // Custody still requires the holder's approval.
        wrap.mint(address(0xB0B), 9, "ipfs://wrap/9");
        uint256[] memory nid = new uint256[](1);
        nid[0] = 9;
        vm.expectRevert(bytes("NOT_OWNER"));
        vm.prank(holder);
        bridge.sendERC721UsingNative{value: 0}(1, address(wrap), nid);
    }
}

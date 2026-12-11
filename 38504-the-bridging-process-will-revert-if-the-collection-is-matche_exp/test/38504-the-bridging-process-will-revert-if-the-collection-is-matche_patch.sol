// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): L1BridgeLike._verifyRequestAddresses()
// records the L1<->L2 pairing from the request when it carries both addresses and neither
// is mapped on L1 yet, as the audit finding recommends. Everything else is the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/38504-the-bridging-process-will-revert-if-the-collection-is-matche.sol";

// Patch verification for finding 38504 (ArkProject L1 bridge: withdrawal of a collection
// whose pairing was only recorded on L2 reverts forever with InvalidCollectionL1Address()).
// The control (the withdrawal reverts and the NFT stays stuck on the original code) is the
// PoC's own test, test/38504-the-bridging-process-will-revert-if-the-collection-is-matche_exp.sol.
//
// Run offline: forge test --offline -vv
contract ArkBridge38504PatchTest is Test {
    address internal constant RECIPIENT = address(0xBEEF);

    /// @dev Storage slots of L1BridgeLike's internal mappings (slot 0: _l2ToL1Addresses,
    ///      slot 1: _l1ToL2Addresses), read with vm.load since they have no getters.
    function _l2ToL1(L1BridgeLike bridge, uint256 l2) internal view returns (address) {
        return address(uint160(uint256(vm.load(address(bridge), keccak256(abi.encode(l2, uint256(0)))))));
    }

    function _l1ToL2(L1BridgeLike bridge, address l1) internal view returns (uint256) {
        return uint256(vm.load(address(bridge), keccak256(abi.encode(l1, uint256(1)))));
    }

    /// Same run, patched bridge: the withdrawal goes through, so the exploit's check that
    /// it reverted fails and the run is rolled back. The same withdrawal then releases the
    /// NFT to its recipient instead of leaving it stuck in the bridge.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC721 collection = exploit.collection();
        L1BridgeLike bridge = exploit.bridge();
        address user = exploit.user();
        uint256 tokenId = exploit.TOKEN_ID();
        uint256 l2Id = exploit.COLLECTION_L2_ID();
        assertEq(collection.ownerOf(tokenId), address(bridge), "setup: NFT escrowed in the bridge");
        assertEq(_l2ToL1(bridge, l2Id), address(0), "setup: no L1 mapping");

        vm.expectRevert(bytes("harm not demonstrated: withdraw should revert"));
        exploit.run();

        // The same relayed withdrawal (real L1 address + L2 id, nothing mapped on L1)
        // now succeeds: the NFT leaves the bridge and reaches the user.
        address verified = bridge.withdrawTokens(address(collection), l2Id, tokenId, user);
        assertEq(verified, address(collection), "verified as the real L1 collection");
        assertEq(collection.ownerOf(tokenId), user, "NFT released to the user");
        assertEq(_l2ToL1(bridge, l2Id), address(collection), "L2 -> L1 pairing recorded");
        assertEq(_l1ToL2(bridge, address(collection)), l2Id, "L1 -> L2 pairing recorded");
        console2.log("NFT owner after patched withdrawal");
        console2.log(collection.ownerOf(tokenId));
    }

    /// Once recorded, the pairing is enforced: a later withdrawal of the same collection
    /// takes the "all addresses match" branch, and a request that disagrees with the
    /// recorded pairing still reverts.
    function test_patched_pairingRecordedThenEnforced() public {
        MockERC721 collection = new MockERC721();
        L1BridgeLike bridge = new L1BridgeLike(collection);
        uint256 l2Id = 0xC0FFEE;
        collection.mint(address(bridge), 1);
        collection.mint(address(bridge), 2);
        collection.mint(address(bridge), 3);

        // First L2->L1 withdrawal of a collection that was bridged L1->L2: records the pairing.
        assertEq(bridge.withdrawTokens(address(collection), l2Id, 1, RECIPIENT), address(collection));
        assertEq(collection.ownerOf(1), RECIPIENT);

        // Second withdrawal: both mappings now match the request.
        assertEq(bridge.withdrawTokens(address(collection), l2Id, 2, RECIPIENT), address(collection));
        assertEq(collection.ownerOf(2), RECIPIENT);

        // A request for the same L2 collection with a different L1 address is rejected.
        vm.expectRevert(L1BridgeLike.InvalidCollectionL1Address.selector);
        bridge.withdrawTokens(address(0xDEAD), l2Id, 3, RECIPIENT);

        // A request for the same L1 collection with a different L2 id is rejected.
        vm.expectRevert(L1BridgeLike.InvalidCollectionL1Address.selector);
        bridge.withdrawTokens(address(collection), 0xBADBAD, 3, RECIPIENT);
        assertEq(collection.ownerOf(3), address(bridge), "rejected requests release nothing");

        // The L2-only branch now returns the recorded L1 address.
        assertEq(bridge.withdrawTokens(address(0), l2Id, 3, RECIPIENT), address(collection));
        assertEq(collection.ownerOf(3), RECIPIENT);
    }

    /// The first-ever L2->L1 bridge of a collection (request carries only the L2 address)
    /// is unchanged: it returns address(0) and records nothing.
    function test_patched_firstTimeBridgeUnchanged() public {
        MockERC721 collection = new MockERC721();
        L1BridgeLike bridge = new L1BridgeLike(collection);
        collection.mint(address(bridge), 1);

        assertEq(bridge.withdrawTokens(address(0), 0xC0FFEE, 1, RECIPIENT), address(0));
        assertEq(collection.ownerOf(1), RECIPIENT);
        assertEq(_l2ToL1(bridge, 0xC0FFEE), address(0), "nothing recorded");
    }
}

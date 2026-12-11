// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Starklane gains the
// collectionTransferOwnership and collectionUpgrade admin forwarders the audit report asks
// for (the L1 counterparts of L2's collection_transfer_ownership / collection_upgrade).
// Everything else, including the Exploit and the run it performs, is the vulnerable file.
import "../patch/src/test/38512-bridge-is-unable-to-transfer-ownership-and-upgrade-on-erc721.sol";

// Patch verification for finding 38512 (the L1 bridge cannot hand off or upgrade its
// ERC721Bridgeable). The control (the transfer reverts and the old bridge mints 5 NFTs on
// the original code) is the PoC's own test,
// test/38512-bridge-is-unable-to-transfer-ownership-and-upgrade-on-erc721_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38512PatchTest is Test {
    address internal constant REPLACEMENT = address(0xB0B);

    /// Same run, patched bridge: the admin's collectionTransferOwnership call now succeeds,
    /// so the run's check that it reverted fails and nothing is minted. Then the hand-off the
    /// run attempted is done for real, and the old bridge can no longer mint.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Starklane bridge = e.bridge();
        ERC721Bridgeable collection = e.collection();
        assertEq(collection.owner(), address(bridge), "bridge owns the collection");

        vm.expectRevert(bytes("ownership transfer must revert"));
        e.run();

        // The run was rolled back: nothing minted to the old bridge.
        assertEq(collection.balanceOf(address(bridge)), 0, "old bridge minted nothing");
        assertEq(collection.ownerOf(0), address(0), "id 0 unminted");
        assertEq(collection.ownerOf(4), address(0), "id 4 unminted");

        // The same call the run made, from the same bridge admin, now moves ownership.
        vm.prank(address(e));
        bridge.collectionTransferOwnership(address(collection), REPLACEMENT);
        assertEq(collection.owner(), REPLACEMENT, "collection handed to the replacement");

        // The old (compromised) bridge is locked out of mintFromBridge.
        for (uint256 id = 0; id < 5; id++) {
            vm.prank(address(e));
            vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, address(bridge)));
            bridge.mintToSelf(id);
        }
        assertEq(collection.balanceOf(address(bridge)), 0, "old bridge balance stays 0");

        // The replacement can mint as the new collection owner.
        vm.prank(REPLACEMENT);
        collection.mintFromBridge(REPLACEMENT, 0);
        assertEq(collection.ownerOf(0), REPLACEMENT, "new owner mints");
        console2.log("patched owner is replacement", collection.owner() == REPLACEMENT ? 1 : 0);
        console2.log("old bridge balance", collection.balanceOf(address(bridge)));
    }

    /// The forwarders are admin-only and the honest bridge flow is unchanged: the bridge
    /// still mints while it owns the collection, the upgrade forwarder reaches the
    /// collection's upgradeToAndCall, and non-admins cannot use either forwarder.
    function test_patched_adminForwardersAndMintStillWork() public {
        address admin = address(0xA11CE);
        address stranger = address(0xBAD);
        Starklane bridge = new Starklane(admin);
        ERC721Bridgeable collection = bridge.collection();

        // Normal withdraw mint, before any hand-off.
        vm.prank(admin);
        bridge.mintToSelf(7);
        assertEq(collection.ownerOf(7), address(bridge), "bridge mints while owner");
        assertEq(collection.balanceOf(address(bridge)), 1, "balance");

        // Non-admins cannot hand off or upgrade the collection.
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        bridge.collectionTransferOwnership(address(collection), stranger);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        bridge.collectionUpgrade(address(collection), address(0x1234), "");
        assertEq(collection.owner(), address(bridge), "owner unchanged");

        // The upgrade forwarder calls upgradeToAndCall as the collection owner.
        vm.expectCall(
            address(collection),
            abi.encodeCall(ERC721Bridgeable.upgradeToAndCall, (address(0x1234), hex"c0ffee"))
        );
        vm.prank(admin);
        bridge.collectionUpgrade(address(collection), address(0x1234), hex"c0ffee");

        // Unknown selectors still hit the fallback and revert.
        vm.prank(admin);
        (bool ok, bytes memory ret) = address(bridge).call(abi.encodeWithSignature("doesNotExist()"));
        assertFalse(ok, "fallback still reverts");
        assertEq(bytes4(ret), NotSupportedError.selector, "NotSupportedError");

        // Admin hands the collection to a new bridge; the new owner mints, the old one cannot.
        address newBridge = address(0xB21D6E);
        vm.prank(admin);
        bridge.collectionTransferOwnership(address(collection), newBridge);
        assertEq(collection.owner(), newBridge, "new bridge owns the collection");
        vm.prank(newBridge);
        collection.mintFromBridge(address(0xCAFE), 8);
        assertEq(collection.ownerOf(8), address(0xCAFE), "new bridge mints");
        assertEq(collection.ownerOf(7), address(bridge), "earlier token untouched");
    }
}

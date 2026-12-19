// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched NFTFloorOracle: asset and feeder indices are uint32 (patch/fix.diff).
// NFTFloorOracleFixed is unchanged and is not the patch under test.
import {
    Exploit,
    NFTFloorOracle
} from "../patch/src/test/25724-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr.sol";

// The control (truncation corrupts asset #1 on the original code) is the PoC's own test,
// test/25724-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract NFTFloorOracleIndexTruncationPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint160 internal constant ASSET_BASE = 0x1000;
    uint256 internal constant NUM_ASSETS = 257;

    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("asset #1 array slot not corrupted"));
        e.run();

        // The whole run rolled back, including the marker mint.
        assertEq(e.vulnAddr(), address(0), "oracle deploy committed");
        assertFalse(e.buggySlotZeroed(), "corrupted slot recorded");
        assertEq(e.buggyAsset257Index(), 0, "index recorded");
        assertEq(e.sinkMarkerBalance(), 0, "marker minted");

        // Same adds and the same remove, without the exploit's trailing require.
        NFTFloorOracle oracle = new NFTFloorOracle();
        address[] memory batch = _batch(ASSET_BASE, NUM_ASSETS);
        address asset1 = batch[0];
        address asset257 = batch[NUM_ASSETS - 1];
        oracle.addAssets(batch);

        (bool reg257, uint32 idx257,) = oracle.assetFeederMap(asset257);
        (bool reg1, uint32 idx1,) = oracle.assetFeederMap(asset1);
        assertTrue(reg257, "asset #257 not registered");
        assertEq(idx257, 256, "asset #257 index");
        assertTrue(reg1, "asset #1 not registered");
        assertEq(idx1, 0, "asset #1 index");

        oracle.removeAsset(asset257);

        assertEq(oracle.assets(0), asset1, "asset #1 slot");
        assertEq(oracle.assets(256), address(0), "asset #257 slot");
        assertEq(oracle.assetsLength(), 257, "length");
        (bool reg1After,,) = oracle.assetFeederMap(asset1);
        (bool reg257After,,) = oracle.assetFeederMap(asset257);
        assertTrue(reg1After, "asset #1 registration");
        assertFalse(reg257After, "asset #257 still registered");

        console2.log("asset #257 index before remove");
        console2.log(idx257);
        console2.log("assets[0] after removeAsset(asset #257)");
        console2.log(oracle.assets(0));
    }

    /// Honest registration still works below and past the old 255 cap.
    function test_patched_removalPast255KeepsEarlierEntries() public {
        NFTFloorOracle oracle = new NFTFloorOracle();

        address[] memory three = _batch(0x3000, 3);
        oracle.addAssets(three);
        oracle.removeAsset(three[1]);
        assertEq(oracle.assets(0), three[0], "neighbor 0");
        assertEq(oracle.assets(1), address(0), "removed middle");
        assertEq(oracle.assets(2), three[2], "neighbor 2");
        assertEq(oracle.assetsLength(), 3, "delete does not pop");
        (bool r0, uint32 i0,) = oracle.assetFeederMap(three[0]);
        (bool r1,,) = oracle.assetFeederMap(three[1]);
        (bool r2, uint32 i2,) = oracle.assetFeederMap(three[2]);
        assertTrue(r0 && r2, "neighbors stay registered");
        assertFalse(r1, "middle unregistered");
        assertEq(i0, 0, "first index");
        assertEq(i2, 2, "third index");

        address[] memory dup = new address[](1);
        dup[0] = three[0];
        vm.expectRevert(bytes("NFTOracle: asset existed"));
        oracle.addAssets(dup);
        vm.expectRevert(bytes("NFTOracle: asset not existed"));
        oracle.removeAsset(three[1]);

        address[] memory feeders = _batch(0xA000, NUM_ASSETS);
        oracle.addFeeders(feeders);
        oracle.removeFeeder(feeders[NUM_ASSETS - 1]);
        assertEq(oracle.feeders(0), feeders[0], "feeder #1");
        assertEq(oracle.feeders(255), feeders[255], "feeder #256");
        vm.expectRevert(bytes(""));
        oracle.feeders(256);
        assertTrue(oracle.hasRole(oracle.UPDATER_ROLE(), feeders[0]), "feeder #1 role");
        assertFalse(oracle.hasRole(oracle.UPDATER_ROLE(), feeders[NUM_ASSETS - 1]), "feeder #257 role");

        oracle.removeFeeder(feeders[0]);
        assertEq(oracle.feeders(0), feeders[255], "swapped last feeder");
        assertFalse(oracle.hasRole(oracle.UPDATER_ROLE(), feeders[0]), "feeder #1 role cleared");
        assertTrue(oracle.hasRole(oracle.UPDATER_ROLE(), feeders[1]), "feeder #2 role");

        console2.log("feeder #1 still at feeders[0] after removing feeder #257");
        console2.log(feeders[0]);
    }

    function _batch(uint160 base, uint256 n) internal pure returns (address[] memory batch) {
        batch = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            batch[i] = address(base + uint160(i));
        }
    }
}

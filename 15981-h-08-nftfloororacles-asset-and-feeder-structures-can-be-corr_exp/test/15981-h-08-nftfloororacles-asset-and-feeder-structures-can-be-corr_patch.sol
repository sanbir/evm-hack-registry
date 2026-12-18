// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NFTFloorOracle stores the
// asset index as uint32 instead of uint8 and assigns uint32(assets.length - 1), as the
// Code4rena H-08 recommendation asks. The Exploit and its run are unchanged apart from
// the local variable that receives indexOf(), which now has the index's type.
import "../patch/src/test/15981-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr.sol";

// Patch verification for finding 15981 (ParaSpace NFTFloorOracle uint8 index truncation).
// The control (the index wraps and removeAsset wipes the wrong slot on the original code)
// is the PoC's own test, test/15981-h-08-nftfloororacles-asset-and-feeder-structures-can-be-corr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding15981PatchTest is Test {
    address internal constant FIRST = address(0x1);
    address internal constant VICTIM_ASSET = address(0xA11CE);

    /// Same run, patched oracle: asset #257 gets index 256, not 0, so the exploit's check
    /// that the index wrapped fails and nothing is removed.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        NFTFloorOracle oracle = e.oracle();

        vm.expectRevert(bytes("should wrap to 0"));
        e.run();

        // The run was rolled back: 256 seeded assets, FIRST still at slot 0, nothing added.
        assertEq(oracle.assetCount(), 256, "length unchanged");
        assertEq(oracle.assetAt(0), FIRST, "FIRST still in slot 0");
        assertEq(oracle.indexOf(FIRST), 0, "FIRST index 0");
        assertFalse(e.wrongAssetDeleted(), "no wrong delete");

        // The same steps the exploit takes, done directly on the patched oracle:
        // add asset #257, then remove it. The right slot is cleared.
        oracle.addAsset(VICTIM_ASSET);
        assertEq(oracle.assetCount(), 257, "length 257");
        uint32 victimIdx = oracle.indexOf(VICTIM_ASSET);
        assertEq(victimIdx, 256, "index 256, no wrap");
        assertEq(oracle.assetAt(256), VICTIM_ASSET, "stored at 256");

        oracle.removeAsset(VICTIM_ASSET);
        assertEq(oracle.assetAt(256), address(0), "slot 256 cleared");
        assertEq(oracle.assetAt(0), FIRST, "FIRST untouched");
        (bool firstReg, uint32 firstIdx,) = oracle.assetFeederMap(FIRST);
        assertTrue(firstReg, "FIRST registered");
        assertEq(firstIdx, 0, "FIRST index still 0");
        (bool victimReg,,) = oracle.assetFeederMap(VICTIM_ASSET);
        assertFalse(victimReg, "VICTIM_ASSET unregistered");
        console2.log("asset #257 index on patched oracle");
        console2.log(uint256(victimIdx));
    }

    /// The patched oracle still adds and removes assets correctly, below and above the old
    /// uint8 limit: every index matches its array slot and a removal clears only its own slot.
    function test_patched_addRemoveKeepsIndicesPast255() public {
        NFTFloorOracle oracle = new NFTFloorOracle();

        // Small set: add three, remove the middle one.
        address a = address(0xAAA1);
        address b = address(0xAAA2);
        address c = address(0xAAA3);
        oracle.addAsset(a);
        oracle.addAsset(b);
        oracle.addAsset(c);
        assertEq(oracle.indexOf(b), 1, "b at 1");
        oracle.removeAsset(b);
        assertEq(oracle.assetAt(0), a, "a kept");
        assertEq(oracle.assetAt(1), address(0), "b slot cleared");
        assertEq(oracle.assetAt(2), c, "c kept");
        assertEq(oracle.indexOf(c), 2, "c index 2");
        vm.expectRevert(bytes("missing"));
        oracle.removeAsset(b);
        vm.expectRevert(bytes("exists"));
        oracle.addAsset(a);

        // Grow past 255 (3 + 297 = 300 entries): every index equals its slot.
        oracle.seedAssets(297); // 0x1 .. 0x129, slots 3 .. 299
        assertEq(oracle.assetCount(), 300, "300 entries");
        for (uint256 i = 3; i < 300; i++) {
            address asset = oracle.assetAt(i);
            assertEq(uint256(oracle.indexOf(asset)), i, "index == slot");
        }

        // Remove the asset at slot 299 (uint8 would have stored 43): only slot 299 is cleared.
        address last = oracle.assetAt(299);
        address atOldWrap = oracle.assetAt(43);
        oracle.removeAsset(last);
        assertEq(oracle.assetAt(299), address(0), "slot 299 cleared");
        assertEq(oracle.assetAt(43), atOldWrap, "slot 43 untouched");
        (bool reg,,) = oracle.assetFeederMap(atOldWrap);
        assertTrue(reg, "slot 43 asset still registered");

        // Re-adding the removed asset appends it with the right index.
        oracle.addAsset(last);
        assertEq(oracle.indexOf(last), 300, "re-added at 300");
        assertEq(oracle.assetAt(300), last, "stored at 300");
    }
}

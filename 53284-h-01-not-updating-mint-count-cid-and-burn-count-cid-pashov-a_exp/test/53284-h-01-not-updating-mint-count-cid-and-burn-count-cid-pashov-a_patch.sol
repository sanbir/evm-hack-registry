// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _mintBatch now
// calls _safeMint, so a batch checks maxSupply and writes MINT_COUNT_CID, and
// _burnBatch writes BURN_COUNT_CID. That is the accounting the deployed
// GameItems uses (_confirmMintBatch / _confirmBurn). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/53284-h-01-not-updating-mint-count-cid-and-burn-count-cid-pashov-a.sol";

// Patch verification for finding 53284 (mintBatch / burnBatch skip the supply counters).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53284-h-01-not-updating-mint-count-cid-and-burn-count-cid-pashov-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract GigaverseMintCountPatchTest is Test {
    /// Same attack, patched GameItems: mintBatch writes MINT_COUNT_CID to 10, so the
    /// later mint of 10 reverts and the whole run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(abi.encodeWithSelector(GameItems.NotEnoughSupply.selector, 20, 10));
        e.run();

        assertEq(e.items().minted(e.ID()), 0, "rolled-back run leaves MINT_COUNT at 0");
        assertEq(e.items().balanceOf(e.ID(), address(e)), 0, "no items credited");
        assertEq(e.item().balanceOf(address(e)), 0, "no ITEM tokens paid");
        assertEq(e.items().maxSupply(e.ID()), 10, "cap is still 10");
    }

    /// Honest mint, mintBatch, and burnBatch still work and keep the counters in sync.
    function test_patched_batchMintAndBurnUpdateCounters() public {
        MockToken item = new MockToken("ITEM", "ITEM", 0);
        GameItems items = new GameItems(address(this), item);
        items.setMaxSupply(1, 10);

        uint256[] memory ids = new uint256[](1);
        uint256[] memory amounts = new uint256[](1);
        ids[0] = 1;
        amounts[0] = 6;
        items.mintBatch(address(this), ids, amounts);
        assertEq(items.minted(1), 6, "batch writes MINT_COUNT");
        assertEq(items.balanceOf(1, address(this)), 6, "batch credits the holder");
        assertEq(item.balanceOf(address(this)), 6, "batch pays ITEM tokens");

        items.mint(address(this), 1, 4);
        assertEq(items.minted(1), 10, "single mint fills the remaining cap");
        assertEq(items.balanceOf(1, address(this)), 10, "holder has the cap");

        vm.expectRevert(abi.encodeWithSelector(GameItems.NotEnoughSupply.selector, 11, 10));
        items.mint(address(this), 1, 1);
        vm.expectRevert(abi.encodeWithSelector(GameItems.NotEnoughSupply.selector, 11, 10));
        amounts[0] = 1;
        items.mintBatch(address(this), ids, amounts);
        assertEq(item.balanceOf(address(this)), 10, "no eleventh item is paid");

        amounts[0] = 3;
        items.burnBatch(address(this), ids, amounts);
        assertEq(items.burned(1), 3, "batch burn writes BURN_COUNT");
        assertEq(items.balanceOf(1, address(this)), 7, "burn reduces the holder balance");
        assertEq(items.minted(1), 10, "mint count is unchanged by a burn");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): burnObject and
// burnBatchObject now use onlyBurnWhitelist, the craft-logic whitelist PHI
// shipped. Everything else is the vulnerable file, including the Exploit and
// the attack it runs.
import "../patch/src/test/43697-h-01-anyone-can-burn-any-nfts-of-other-users-in-the-material.sol";

// Patch verification for finding 43697 (anyone can burn another user's object).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43697-h-01-anyone-can-burn-any-nfts-of-other-users-in-the-material_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43697PatchTest is Test {
    address constant CRAFT_LOGIC = address(0xC0A7);

    /// Same attack, patched MaterialObject: the stranger's burnObject reverts,
    /// so run() rolls back. A later mint leaves object 7 with the holder.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MaterialObject material = e.material();
        Holder holder = e.holder();
        BurnedMarker marker = e.marker();

        vm.expectRevert(MaterialObject.UnauthorizedCaller.selector);
        e.run();

        assertEq(material.ownerOf(7), address(0), "mint rolled back");
        assertEq(material.balanceOf(address(holder), 7), 0, "no balance left minted");
        assertEq(marker.balanceOf(address(e)), 0, "marker stayed 0");

        material.mintObject(address(holder), 7, 1);
        vm.expectRevert(MaterialObject.UnauthorizedCaller.selector);
        material.burnObject(address(holder), 7, 1);

        assertEq(material.ownerOf(7), address(holder), "holder still owns 7");
        assertEq(material.balanceOf(address(holder), 7), 1, "balance stays 1");
        assertEq(marker.balanceOf(address(e)), 0, "nothing marked burned");
    }

    /// The craft-logic address pinned at construction can still burn a holder's
    /// object, including the batch path. A stranger still cannot.
    function test_patched_craftLogicCanBurn() public {
        MaterialObject material = new MaterialObject(CRAFT_LOGIC);
        Holder holder = new Holder();
        Holder other = new Holder();

        material.mintObject(address(holder), 7, 1);
        material.mintObject(address(other), 8, 1);

        vm.prank(CRAFT_LOGIC);
        material.burnObject(address(holder), 7, 1);
        assertEq(material.ownerOf(7), address(0), "craft logic burned object 7");
        assertEq(material.balanceOf(address(holder), 7), 0, "holder balance cleared");
        assertEq(material.ownerOf(8), address(other), "the other object stays");
        assertEq(material.balanceOf(address(other), 8), 1, "other balance stays 1");

        uint256[] memory ids = new uint256[](1);
        uint256[] memory amounts = new uint256[](1);
        ids[0] = 8;
        amounts[0] = 1;
        vm.prank(CRAFT_LOGIC);
        material.burnBatchObject(address(other), ids, amounts);
        assertEq(material.ownerOf(8), address(0), "craft logic burned object 8");
        assertEq(material.balanceOf(address(other), 8), 0, "other balance cleared");

        material.mintObject(address(holder), 9, 1);
        vm.expectRevert(MaterialObject.UnauthorizedCaller.selector);
        material.burnObject(address(holder), 9, 1);
        assertEq(material.ownerOf(9), address(holder), "stranger cannot burn object 9");
        assertEq(material.balanceOf(address(holder), 9), 1, "object 9 balance stays 1");
    }
}

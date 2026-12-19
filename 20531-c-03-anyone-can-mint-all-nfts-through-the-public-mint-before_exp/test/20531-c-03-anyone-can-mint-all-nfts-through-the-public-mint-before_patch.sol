// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched HoneyBox: _canMintHoneyJar reverts when publicMintTime is 0 (Pashov C-03).
// HoneyBoxFixed and Exploit are unchanged. The original test is the control.
import {Exploit, Pay, HoneyJar, HoneyBox} from
    "../patch/src/test/20531-c-03-anyone-can-mint-all-nfts-through-the-public-mint-before.sol";

contract Finding20531PatchTest is Test {
    /// Same attack, patched HoneyBox: bundle 0 was never created, so the mint reverts
    /// and the caller keeps the 9.9.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.honey().balanceOf(address(e)), 0, "none yet");
        assertEq(e.pay().balanceOf(address(e)), 9.9 ether, "holds 9.9");
        assertEq(e.box().bundlesAdded(), 0, "no bundle");
        (, uint256 openAt,) = e.box().slumberParties(0);
        assertEq(openAt, 0, "unset time");

        vm.expectRevert(bytes("NotSleeping"));
        e.run();

        assertEq(e.honey().balanceOf(address(e)), 0, "no jars");
        assertEq(e.box().minted(0), 0, "supply untouched");
        assertEq(e.box().bundlesAdded(), 0, "still no bundle");
        assertEq(e.pay().balanceOf(address(e.box())), 0, "nothing paid");
        assertEq(e.pay().balanceOf(address(e)), 9.9 ether, "caller keeps 9.9");
        assertEq(e.mintedJars(), 0, "counter untouched");
        assertFalse(e.supplyClosed(), "not closed");
    }

    /// A party with a real open time still mints at 0.099, and the future-time
    /// gate still closes the sale. The reduced model has no addBundle, so the
    /// test writes the two fields a created party would store.
    function test_patched_scheduledPartyMintsAtPrice() public {
        Pay pay = new Pay();
        HoneyJar honey = new HoneyJar();
        HoneyBox box = new HoneyBox(honey, pay);
        _setParty(box, 1, 2);

        (uint8 id, uint256 openAt, bool awake) = box.slumberParties(1);
        assertEq(id, 1, "party id");
        assertEq(openAt, 2, "opens at 2");
        assertFalse(awake, "awake untouched");
        assertEq(block.timestamp, 1, "before open");

        pay.mint(address(this), 9.9 ether);
        pay.approve(address(box), 9.9 ether);

        vm.expectRevert(bytes("GeneralMintNotOpen"));
        box.mekHoneyJarWithERC20(1, 100);
        assertEq(honey.balanceOf(address(this)), 0, "closed mint");
        assertEq(pay.balanceOf(address(box)), 0, "no early payment");

        vm.warp(2);
        box.mekHoneyJarWithERC20(1, 100);
        assertEq(honey.balanceOf(address(this)), 100, "100 jars");
        assertEq(box.minted(1), 100, "counted on party 1");
        assertEq(box.minted(0), 0, "bundle 0 empty");
        assertEq(pay.balanceOf(address(box)), 9.9 ether, "paid 9.9");
        assertEq(pay.balanceOf(address(this)), 0, "payer spent 9.9");

        vm.expectRevert(bytes("MekingTooManyHoneyJars"));
        box.mekHoneyJarWithERC20(1, 1);
        assertEq(honey.balanceOf(address(this)), 100, "max holds");

        pay.mint(address(this), 0.099 ether);
        pay.approve(address(box), 0.099 ether);
        vm.expectRevert(bytes("NotSleeping"));
        box.mekHoneyJarWithERC20(0, 1);
        assertEq(box.minted(0), 0, "unset bundle still closed");
        assertEq(honey.balanceOf(address(this)), 100, "still 100");
    }

    /// slumberParties is slot 2. publicMintTime does not pack with bundleId.
    function _setParty(HoneyBox box, uint8 bundleId, uint256 openAt) internal {
        bytes32 base = keccak256(abi.encode(uint256(bundleId), uint256(2)));
        vm.store(address(box), base, bytes32(uint256(bundleId)));
        vm.store(address(box), bytes32(uint256(base) + 1), bytes32(openAt));
    }
}

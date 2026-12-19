// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched Guild: execute requires totalLocked >= 1000 ether before the transfer,
// the floor DXdao added as minimumTokensLockedForProposalCreation (PR 182), applied
// here because this model has no createProposal. GuildFixed in the file is unchanged.
import "../patch/src/test/19345-low-totallocked-may-result-in-guild-takeover-sigmaprime-none.sol";

// The control (the 1 wei lock moves 100e18 on the original Guild) is
// test/19345-low-totallocked-may-result-in-guild-takeover-sigmaprime-none_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding19345PatchTest is Test {
    /// Same Exploit.run(): lock 1 wei and execute 100e18. The new floor reverts,
    /// and a treasury minted before that call stays in the guild.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        Guild guild = e.guild();
        assertEq(asset.balanceOf(address(guild)), 0, "setup: nothing minted");
        assertEq(asset.balanceOf(address(e)), 0, "setup: attacker empty");

        vm.expectRevert(bytes("threshold"));
        e.run();

        assertEq(asset.balanceOf(address(guild)), 0, "mint rolled back");
        assertEq(asset.balanceOf(address(e)), 0, "attacker received nothing");
        assertEq(e.taken(), 0, "no profit recorded");
        assertEq(guild.totalLocked(), 0, "dust lock rolled back");

        // Same calls with the 100e18 already in the guild, as in the control.
        asset.mint(address(guild), 100 ether);
        guild.lock(1);
        assertEq(guild.totalLocked(), 1, "electorate is 1 wei");
        vm.expectRevert(bytes("threshold"));
        guild.execute(address(this), 100 ether);
        assertEq(asset.balanceOf(address(guild)), 100 ether, "treasury stays");
        assertEq(asset.balanceOf(address(this)), 0, "caller received nothing");
    }

    /// A lock of 1000 ether can still spend the treasury, and only a majority can.
    function test_patched_majorityAboveFloorCanExecute() public {
        Asset asset = new Asset();
        Guild guild = new Guild(asset);
        asset.mint(address(guild), 100 ether);

        guild.lock(1000 ether);
        vm.prank(address(0xBEEF));
        guild.lock(1000 ether);
        assertEq(guild.totalLocked(), 2000 ether, "floor is met");

        vm.expectRevert(bytes("majority"));
        guild.execute(address(this), 100 ether);
        assertEq(asset.balanceOf(address(guild)), 100 ether, "minority cannot spend");

        guild.lock(1);
        assertEq(guild.locked(address(this)), 1000 ether + 1, "caller is now the majority");
        guild.execute(address(this), 40 ether);
        assertEq(asset.balanceOf(address(this)), 40 ether, "requested amount paid");
        assertEq(asset.balanceOf(address(guild)), 60 ether, "unspent treasury stays");
        assertEq(guild.totalLocked(), 2000 ether + 1, "execute does not change locks");
    }
}

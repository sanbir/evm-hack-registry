// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Guild.createProposal
// requires totalLocked >= minimumTokensLockedForProposalCreation before the
// percentage check, the check DXdao shipped in PR #182. This model has no
// setConfig, so the floor is the control's 1 ether. Everything else, including
// the Exploit and GuildFixed, is the vulnerable file.
import "../patch/src/test/19347-zero-totallocked-allows-everyone-to-create-proposals-sigmapr.sol";

// Patch verification for finding 19347 (zero totalLocked lets anyone create a proposal).
// The control (the attack succeeds on the original Guild, and GuildFixed rejects a
// stranger) is the PoC's own test,
// test/19347-zero-totallocked-allows-everyone-to-create-proposals-sigmapr_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract Finding19347PatchTest is Test {
    /// Same attack, patched Guild: createProposal reverts, the mint of 100e18 rolls
    /// back, and the stranger is paid nothing.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        Guild guild = e.guild();
        uint256 guildBefore = asset.balanceOf(address(guild));
        uint256 attackerBefore = asset.balanceOf(address(e));

        assertEq(guildBefore, 0, "guild starts empty");
        assertEq(attackerBefore, 0, "stranger starts empty");
        assertEq(guild.totalLocked(), 0, "nothing locked");
        assertEq(guild.locked(address(e)), 0, "stranger has no lock");
        assertEq(guild.getVotingPowerForProposalCreation(), 0, "percentage of zero is still zero");
        assertEq(guild.minimumTokensLockedForProposalCreation(), 1 ether, "floor is 1 ether");

        vm.expectRevert(bytes("ERC20Guild: Not enough tokens locked to create a proposal"));
        e.run();

        assertEq(e.taken(), 0, "no payout recorded");
        assertEq(asset.balanceOf(address(guild)), guildBefore, "guild balance unchanged");
        assertEq(asset.balanceOf(address(e)), attackerBefore, "stranger received nothing");
        assertEq(guild.totalLocked(), 0, "still nothing locked");
        assertEq(guild.locked(address(e)), 0, "caller never locked");
        emit log_named_decimal_uint("patched: stranger balance", asset.balanceOf(address(e)), 18);
        emit log_named_decimal_uint("patched: guild balance", asset.balanceOf(address(guild)), 18);
    }

    /// A member whose lock meets totalLocked / 100 can still pass a paying proposal.
    /// Lock accounting is not a token transfer in this model; the slots written here
    /// are the ones the real guild's lockTokens would write.
    function test_patched_memberWithEnoughLockCanCreateProposal() public {
        Asset asset = new Asset();
        Guild guild = new Guild(asset);
        address member = makeAddr("member");
        address stranger = makeAddr("stranger");

        asset.mint(address(guild), 10 ether);
        vm.store(address(guild), bytes32(uint256(1)), bytes32(uint256(100 ether)));
        vm.store(address(guild), keccak256(abi.encode(member, uint256(2))), bytes32(uint256(1 ether)));

        assertEq(guild.totalLocked(), 100 ether, "base is 100e18");
        assertEq(guild.locked(member), 1 ether, "member lock is 1e18");
        assertEq(guild.getVotingPowerForProposalCreation(), 1 ether, "power is totalLocked / 100");
        assertGe(guild.totalLocked(), guild.minimumTokensLockedForProposalCreation(), "base meets the floor");

        vm.prank(member);
        guild.createProposal(member, 10 ether);

        assertEq(asset.balanceOf(member), 10 ether, "proposal pays the member 10e18");
        assertEq(asset.balanceOf(address(guild)), 0, "guild paid 10e18");
        assertEq(guild.locked(member), 1 ether, "member lock unchanged");
        assertEq(guild.totalLocked(), 100 ether, "base unchanged");

        vm.prank(stranger);
        vm.expectRevert(bytes("create"));
        guild.createProposal(stranger, 1 ether);

        assertEq(asset.balanceOf(stranger), 0, "stranger with no lock received nothing");
        assertEq(asset.balanceOf(address(guild)), 0, "failed call moved nothing");
        emit log_named_decimal_uint("honest: member received", asset.balanceOf(member), 18);
        emit log_named_decimal_uint("honest: creation power", guild.getVotingPowerForProposalCreation(), 18);
    }
}

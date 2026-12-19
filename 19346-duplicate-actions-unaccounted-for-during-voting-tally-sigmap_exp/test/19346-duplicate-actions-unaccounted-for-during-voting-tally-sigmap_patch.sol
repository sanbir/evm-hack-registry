// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): EnforcedBinaryGuild
// no longer adds a second no-action, and endProposal rejects only when index 0
// wins. That is the change DXdao shipped in PR 192 (delete EnforcedBinaryGuild,
// tally action 0 in BaseERC20Guild). The Exploit is unchanged.
import {Exploit, GuildToken, BaseERC20Guild, EnforcedBinaryGuild} from "../patch/src/test/19346-duplicate-actions-unaccounted-for-during-voting-tally-sigmap.sol";

// Patch verification for finding 19346 (duplicate no-actions in the voting tally).
// The control (the split no-votes pass on the original code) is the PoC's own test,
// test/19346-duplicate-actions-unaccounted-for-during-voting-tally-sigmap_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19346PatchTest is Test {
    /// Same run, patched guild: createProposal leaves two vote slots, so the exploit's
    /// require(length == 3) reverts before any vote and the 100 tokens stay in the guild.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.token().balanceOf(address(e.base())), 100e18, "guild seeded");
        assertEq(e.token().balanceOf(address(e)), 0, "attacker starts empty");

        vm.expectRevert(bytes("slots"));
        e.run();

        assertEq(e.drained(), 0, "nothing drained");
        assertEq(e.token().balanceOf(address(e)), 0, "attacker still empty");
        assertEq(e.token().balanceOf(address(e.base())), 100e18, "guild keeps 100");
        assertEq(e.base().nextId(), 0, "proposal creation rolled back");
        assertFalse(e.base().executed(0), "nothing executed");
        console2.log("patched guild balance");
        console2.log(e.token().balanceOf(address(e.base())));
    }

    /// One no slot (index 0) and one action. A majority yes transfers the 100 tokens.
    /// A majority no reverts with rejected and the guild keeps them. Index 2 does not exist.
    function test_patched_majorityYesExecutesAndMajorityNoRejects() public {
        GuildToken token = new GuildToken();
        BaseERC20Guild base = new BaseERC20Guild(token);
        EnforcedBinaryGuild guild = new EnforcedBinaryGuild(base);
        token.mint(address(base), 100e18);
        bytes memory data = abi.encodeWithSignature("transfer(address,uint256)", address(this), uint256(100e18));

        uint256 yesId = guild.createProposal(address(token), data);
        assertEq(base.votesLength(yesId), 2, "index 0 no, index 1 action");
        vm.expectRevert(stdError.indexOOBError);
        base.vote(yesId, 2, 40e18);

        base.vote(yesId, 0, 50e18);
        base.vote(yesId, 1, 80e18);
        base.endProposal(yesId);
        assertTrue(base.executed(yesId), "majority yes executes");
        assertEq(token.balanceOf(address(this)), 100e18, "yes transfer");
        assertEq(token.balanceOf(address(base)), 0, "guild paid the yes");

        token.mint(address(base), 100e18);
        uint256 noId = guild.createProposal(address(token), data);
        assertEq(base.votesLength(noId), 2, "second proposal also two slots");
        base.vote(noId, 0, 80e18);
        base.vote(noId, 1, 50e18);
        vm.expectRevert(bytes("rejected"));
        base.endProposal(noId);
        assertFalse(base.executed(noId), "majority no does not execute");
        assertEq(token.balanceOf(address(base)), 100e18, "guild keeps the no");
        assertEq(token.balanceOf(address(this)), 100e18, "no second transfer");
        console2.log("yes executed, no rejected, guild balance");
        console2.log(token.balanceOf(address(base)));
    }
}

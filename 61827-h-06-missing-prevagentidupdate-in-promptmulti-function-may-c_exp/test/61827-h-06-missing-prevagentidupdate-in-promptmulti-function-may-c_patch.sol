// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AgentInference.promptMulti
// starts prevAgentId at type(uint256).max, writes prevAgentId after each TBA load, and
// rejects a zero TBA, as Code4rena H-06 recommends. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the batch it submits.
import "../patch/src/test/61827-h-06-missing-prevagentidupdate-in-promptmulti-function-may-c.sol";

// Patch verification for finding 61827 (promptMulti never updates prevAgentId).
// The control (the batch burns and misdirects on the original code) is the PoC's own
// test, test/61827-h-06-missing-prevagentidupdate-in-promptmulti-function-may-c_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61827PatchTest is Test {
    /// Same batch, patched promptMulti: ID 0 is paid, the later ID 0 is paid again,
    /// and the exploit's require that the first payment burned reverts the run.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Vault vault0 = e.vault0();
        Vault vault1 = e.vault1();

        assertEq(token.balanceOf(address(e)), 60, "setup: payer holds 60");
        assertEq(token.balanceOf(address(0)), 0, "setup: nothing burned");
        assertEq(token.balanceOf(address(vault0)), 0, "setup: vault0 empty");
        assertEq(token.balanceOf(address(vault1)), 0, "setup: vault1 empty");

        vm.expectRevert(bytes("first payment not burned"));
        e.run();

        // The run rolled back: the payer still holds 60, nothing burned or misdirected.
        assertEq(token.balanceOf(address(e)), 60, "payer keeps 60");
        assertEq(token.balanceOf(address(0)), 0, "nothing burned");
        assertEq(token.balanceOf(address(vault0)), 0, "vault0 unpaid after revert");
        assertEq(token.balanceOf(address(vault1)), 0, "vault1 unpaid after revert");
        assertEq(e.burned(), 0, "burned not recorded");
        assertEq(e.misdirected(), 0, "misdirected not recorded");
    }

    /// An honest caller can still batch-pay agents, including ID 0 and a return to
    /// an earlier ID. Consecutive identical IDs reuse the cached TBA.
    function test_patched_promptMultiPaysEachAgent() public {
        Token token = new Token();
        AgentNft registry = new AgentNft();
        Vault vault0 = new Vault();
        Vault vault1 = new Vault();
        AgentInference inference = new AgentInference(token, registry);
        registry.setTba(0, address(vault0));
        registry.setTba(1, address(vault1));

        token.mint(address(this), 90);
        token.approve(address(inference), 90);

        uint256[] memory ids = new uint256[](4);
        ids[0] = 0;
        ids[1] = 1;
        ids[2] = 1;
        ids[3] = 0;
        uint256[] memory amounts = new uint256[](4);
        amounts[0] = 10;
        amounts[1] = 20;
        amounts[2] = 30;
        amounts[3] = 30;

        inference.promptMulti(address(this), ids, amounts);

        assertEq(token.balanceOf(address(this)), 0, "payer spent 90");
        assertEq(token.balanceOf(address(0)), 0, "nothing burned");
        assertEq(token.balanceOf(address(vault0)), 40, "agent 0 got 10+30");
        assertEq(token.balanceOf(address(vault1)), 50, "agent 1 got 20+30");
        assertEq(inference.inferenceCount(0), 2, "two prompts for agent 0");
        assertEq(inference.inferenceCount(1), 2, "two prompts for agent 1");
    }
}

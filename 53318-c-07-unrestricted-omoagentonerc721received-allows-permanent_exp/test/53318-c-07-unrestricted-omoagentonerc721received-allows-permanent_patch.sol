// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoAgent.onERC721Received
// no longer calls _addPositionId, as Pashov C-07 recommended. depositPosition still
// records the id. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/53318-c-07-unrestricted-omoagentonerc721received-allows-permanent.sol";

// Patch verification for finding 53318 (unrestricted OmoAgent.onERC721Received).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53318-c-07-unrestricted-omoagentonerc721received-allows-permanent_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53318PatchTest is Test {
    uint256 internal constant N = 1_000 ether;

    /// Same attack, patched OmoAgent: the hook does not record token id 2, so
    /// the PoC's require(positionCount == 2) reverts and the run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OmoAgent agent = e.agent();
        Asset asset = e.asset();

        vm.expectRevert(bytes("fake tracked"));
        e.run();

        // The run was rolled back: nothing deposited, fake id not tracked.
        assertEq(agent.positionCount(), 0, "no ids after rollback");
        assertFalse(agent.ownedPositions(2), "fake id not tracked");
        assertEq(asset.balanceOf(address(agent)), 0, "nothing stuck");
        assertEq(e.stuck(), 0, "stuck unset after revert");
        console2.log("agent balance after blocked run", asset.balanceOf(address(agent)));
        console2.log("positionCount after blocked run", agent.positionCount());
    }

    /// An honest deposit still records the real id, a direct hook call does not
    /// add a fake id, and topOffToAgent still pays the 1000 to the owner.
    function test_patched_depositAndTopOffStillWork() public {
        Asset asset = new Asset();
        OmoAgent agent = new OmoAgent(asset, true);

        asset.mint(address(this), N);
        asset.approve(address(agent), N);
        agent.nft().mint(address(this), 1);
        agent.depositPosition(1, N);

        assertEq(agent.positionCount(), 1, "real id tracked");
        assertTrue(agent.ownedPositions(1), "position 1 owned");
        assertEq(agent.positionValue(1), N, "backing recorded");
        assertEq(asset.balanceOf(address(agent)), N, "agent holds 1000");

        bytes4 sel = agent.onERC721Received(address(this), address(this), 2, "");
        assertEq(sel, agent.onERC721Received.selector, "hook still returns selector");
        assertEq(agent.positionCount(), 1, "fake id not tracked");
        assertFalse(agent.ownedPositions(2), "id 2 not owned");

        agent.topOffToAgent();
        assertEq(asset.balanceOf(address(this)), N, "owner received 1000");
        assertEq(asset.balanceOf(address(agent)), 0, "agent emptied");
        console2.log("topOff paid", asset.balanceOf(address(this)));
    }
}

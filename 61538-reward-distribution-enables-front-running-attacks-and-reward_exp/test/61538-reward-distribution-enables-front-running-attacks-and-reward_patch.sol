// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Delegation.distribute
// pays only stake that predates the current 1-day epoch, the short-term fix
// Trail of Bits recommended (TOB-CAP-15). The Exploit and the attack it runs
// are unchanged. DelegationFixed is unchanged.
import "../patch/src/test/61538-reward-distribution-enables-front-running-attacks-and-reward.sol";

// Patch verification for finding 61538 (rewards split by live delegation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61538-reward-distribution-enables-front-running-attacks-and-reward_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61538PatchTest is Test {
    /// Same attack, patched Delegation: A's and B's stakes are both from this
    /// epoch, so eligible total is 0, distribute pays nobody, and run() reverts
    /// on the PoC's own "B share" check. The 1000 RWD stays on the contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token reward = e.reward();
        Delegation delegation = e.delegation();
        address vaultA = address(e.vaultA());

        assertEq(delegation.delegated(vaultA), 100 ether, "setup: A delegated 100");
        assertEq(delegation.eligible(vaultA), 0, "setup: A's stake is current-epoch");
        assertEq(reward.balanceOf(address(delegation)), 1000 ether, "setup: pot is 1000");

        vm.expectRevert(bytes("B share"));
        e.run();

        // run() rolled back: B never joined, nobody was paid, the pot is intact.
        assertEq(reward.balanceOf(address(e)), 0, "B received nothing");
        assertEq(reward.balanceOf(vaultA), 0, "A not paid in this epoch either");
        assertEq(reward.balanceOf(address(delegation)), 1000 ether, "pot stays on Delegation");
        assertEq(delegation.delegated(address(e)), 0, "B's same-tx delegate rolled back");
        assertEq(delegation.delegated(vaultA), 100 ether, "A still delegated 100");
        assertEq(delegation.total(), 100 ether, "total still 100");
        assertEq(e.paidB(), 0, "paidB unset");
        assertEq(e.paidA(), 0, "paidA unset");
    }

    /// Honest path: after the epoch rolls, prior stake is eligible. A same-epoch
    /// newcomer still earns nothing on that distribution; the next epoch they share.
    function test_patched_priorEpochStakeStillPaid() public {
        Token reward = new Token("Reward", "RWD", 18);
        Delegation delegation = new Delegation(reward);
        address vaultA = address(0xA11CE);
        address vaultB = address(0xB0B);

        delegation.delegate(vaultA, 100 ether);
        // Absolute warps: via-IR can cache block.timestamp, so timestamp+1 days
        // would rewrite the same value on the second call. 8 days is past the
        // 1-day epoch used by this reduced model.
        vm.warp(8 days);

        reward.mint(address(delegation), 1000 ether);
        delegation.delegate(vaultB, 300 ether);
        assertEq(delegation.eligible(vaultA), 100 ether, "A eligible after epoch roll");
        assertEq(delegation.eligible(vaultB), 0, "B current-epoch stake ineligible");

        delegation.distribute();
        assertEq(reward.balanceOf(vaultA), 1000 ether, "A received the full pot");
        assertEq(reward.balanceOf(vaultB), 0, "B received nothing this epoch");
        assertEq(reward.balanceOf(address(delegation)), 0, "pot fully paid");

        // Next epoch both stakes count: 1000 * 100/400 = 250 and 1000 * 300/400 = 750.
        vm.warp(16 days);
        reward.mint(address(delegation), 1000 ether);
        delegation.distribute();
        assertEq(reward.balanceOf(vaultA), 1250 ether, "A share of second pot");
        assertEq(reward.balanceOf(vaultB), 750 ether, "B share of second pot");
    }
}

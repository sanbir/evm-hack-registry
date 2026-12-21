// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): transfer() skips
// reward credits when msg.sender == to, matching ResolvStakingV2._update, which
// runs checkpoints only when _from != _to. Everything else is the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/61872-resolv-self-transfer-rewards.sol";

// Patch verification for finding 61872 (self-transfer doubles rewards).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61872-resolv-self-transfer-rewards_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61872PatchTest is Test {
    /// Same attack, patched Vulnerable: the self-transfer does not credit
    /// rewards twice, so success stays false and the doubled reward never appears.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.attack();

        Vulnerable bug = e.bug();
        assertFalse(e.success(), "self-transfer must not set the doubled-reward flag");
        assertEq(bug.rewards(address(e)), 0, "self-transfer left rewards at 0");
        assertEq(bug.rewards(address(this)), 0, "unrelated account still has 0 rewards");
    }

    /// Honest transfers to a different address still credit both sides.
    /// A later self-transfer leaves those credits unchanged.
    function test_patched_transferToOtherStillCreditsBoth() public {
        Vulnerable bug = new Vulnerable();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        vm.prank(alice);
        bug.transfer(bob, 5);
        assertEq(bug.rewards(alice), 5, "sender credited on a transfer to another address");
        assertEq(bug.rewards(bob), 5, "recipient credited on a transfer to another address");

        vm.prank(alice);
        bug.transfer(alice, 5);
        assertEq(bug.rewards(alice), 5, "self-transfer does not add a second credit");
        assertEq(bug.rewards(bob), 5, "self-transfer does not change the other account");

        vm.prank(bob);
        bug.transfer(alice, 3);
        assertEq(bug.rewards(bob), 8, "bob credited as sender");
        assertEq(bug.rewards(alice), 8, "alice credited as recipient");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingManager.deactivateValidator
// always calls processValidatorWithdrawals() after recording the rebalance request, as the
// Pashov audit recommends. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/58610-h-02-validatormanager-missing-fund-withdrawal-from-validator.sol";

// Patch verification for finding 58610 (deactivateValidator records a request and never withdraws).
// The control (the balance stays on the validator with the original code) is the PoC's own test,
// test/58610-h-02-validatormanager-missing-fund-withdrawal-from-validator_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58610PatchTest is Test {
    uint256 internal constant STUCK = 1_000e18;

    /// Same run, patched manager: deactivate pulls the 1,000 HYPE to the staking manager, so the
    /// exploit's check that nothing was withdrawn fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Hype hype = e.hype();
        StakingManager manager = e.manager();
        address validator = address(e.validator());

        vm.expectRevert(bytes("vuln withdrew"));
        e.run();

        // The run was rolled back; nothing was left stuck.
        assertEq(e.leftOnValidator(), 0, "no stuck balance recorded");
        assertEq(hype.balanceOf(validator), 0, "validator empty");

        // The same two calls the exploit makes, on the same patched manager: fund, then deactivate.
        manager.fundValidator(STUCK);
        manager.deactivateValidator();
        assertEq(hype.balanceOf(validator), 0, "nothing left on the deactivated validator");
        assertEq(hype.balanceOf(address(manager)), STUCK, "manager received the 1000");
        assertEq(manager.requested(), STUCK, "request recorded");
        assertEq(manager.withdrawn(), STUCK, "request backed by the withdrawal");
        assertFalse(manager.active(), "validator inactive");
        console2.log("manager balance after deactivate", hype.balanceOf(address(manager)));
        console2.log("validator balance after deactivate", hype.balanceOf(validator));
    }

    /// Deactivation still works for both manager configurations, withdraws exactly once (the
    /// former control manager is not paid twice), handles an empty validator, and cannot run twice.
    function test_patched_deactivateWithdrawsOnce() public {
        Hype hype = new Hype();

        // Former control configuration (pullOnDeactivate = true): paid exactly the balance once.
        Validator v1 = new Validator(hype);
        StakingManager m1 = new StakingManager(hype, address(v1), true);
        m1.fundValidator(STUCK);
        m1.deactivateValidator();
        assertEq(hype.balanceOf(address(m1)), STUCK, "pull manager paid once");
        assertEq(hype.balanceOf(address(v1)), 0, "pull validator empty");
        assertEq(m1.withdrawn(), STUCK, "pull manager withdrawn");

        // Empty validator: no request, nothing to pull, deactivation still succeeds.
        Validator v2 = new Validator(hype);
        StakingManager m2 = new StakingManager(hype, address(v2), false);
        m2.deactivateValidator();
        assertFalse(m2.active(), "empty validator deactivated");
        assertEq(m2.requested(), 0, "no request for an empty validator");
        assertEq(m2.withdrawn(), 0, "nothing withdrawn");

        // A second deactivation is still rejected.
        vm.expectRevert(bytes("inactive"));
        m2.deactivateValidator();
    }
}

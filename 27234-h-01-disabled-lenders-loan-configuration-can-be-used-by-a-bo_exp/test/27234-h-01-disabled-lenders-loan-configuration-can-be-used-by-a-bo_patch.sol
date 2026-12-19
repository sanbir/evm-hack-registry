// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LoanManager.createLoan
// requires config.enabled before it draws availablePrincipal, the check Lumin
// added after Pashov H-01. Everything else is the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/27234-h-01-disabled-lenders-loan-configuration-can-be-used-by-a-bo.sol";

// Patch verification for finding 27234 (a disabled loan config still funds createLoan).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/27234-h-01-disabled-lenders-loan-configuration-can-be-used-by-a-bo_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract LuminDisabledLoanConfigPatchTest is Test {
    /// Same attack, patched LoanManager: createLoan reverts on the disabled
    /// config, so the run rolls back. Bob receives nothing and no loan is booked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        LoanManager lm = e.lm();
        Actor bob = e.bob();
        Actor alice = e.alice();

        assertEq(token.balanceOf(address(bob)), 0, "bob starts at 0");
        assertEq(token.balanceOf(address(alice)), 0, "alice starts at 0");
        assertEq(token.balanceOf(address(lm)), 0, "manager starts empty");
        assertEq(lm.loanCounter(), 0);
        assertEq(lm.loanConfigCounter(), 0);

        vm.expectRevert(bytes("config disabled"));
        e.run();

        // The new check reverted inside run(), so Alice's deposit and Bob's
        // borrow both rolled back. The 500 that the vulnerable run paid Bob
        // never moves.
        assertEq(e.bobBorrowed(), 0, "no borrow recorded");
        assertEq(e.aliceReclaimed(), 0, "withdraw never ran");
        assertEq(token.balanceOf(address(bob)), 0, "bob received nothing");
        assertEq(token.balanceOf(address(alice)), 0, "alice balance unchanged");
        assertEq(token.balanceOf(address(lm)), 0, "manager holds nothing");
        assertEq(lm.loanCounter(), 0, "no loan");
        assertEq(lm.loanConfigCounter(), 0, "config creation rolled back");
        console2.log("patched bob balance");
        console2.log(token.balanceOf(address(bob)));
        console2.log("patched loanCounter");
        console2.log(lm.loanCounter());
    }

    /// An enabled config still lends and the principal cap still applies.
    /// Disabling it stops only later borrows; the lender reclaims what was
    /// never lent. A config disabled before any borrow returns in full.
    function test_patched_enabledConfigLendsAndDisableStopsNewLoans() public {
        MockToken token = new MockToken();
        LoanManager lm = new LoanManager(token);
        Actor alice = new Actor(token, lm);
        Actor bob = new Actor(token, lm);

        uint256 configId = alice.createLoanConfig(1000);
        (, bool enabled, uint256 available) = lm.loanConfigs(configId);
        assertTrue(enabled, "new config is enabled");
        assertEq(available, 1000);
        assertEq(token.balanceOf(address(lm)), 1000);

        uint256 loanId = bob.borrow(configId, 400);
        assertEq(loanId, 1);
        assertEq(token.balanceOf(address(bob)), 400, "honest borrow paid");
        (, enabled, available) = lm.loanConfigs(configId);
        assertTrue(enabled);
        assertEq(available, 600);
        assertEq(lm.loanCounter(), 1);

        vm.expectRevert(bytes("exceeds available principal"));
        bob.borrow(configId, 601);
        assertEq(token.balanceOf(address(bob)), 400, "over-cap borrow paid nothing");
        assertEq(lm.loanCounter(), 1);

        alice.disable(configId);
        (, enabled, available) = lm.loanConfigs(configId);
        assertFalse(enabled, "config disabled");
        assertEq(available, 600, "disable does not change unlent principal");

        vm.expectRevert(bytes("config disabled"));
        bob.borrow(configId, 100);
        assertEq(token.balanceOf(address(bob)), 400, "disabled config paid nothing more");
        assertEq(lm.loanCounter(), 1, "no second loan");
        (, , available) = lm.loanConfigs(configId);
        assertEq(available, 600);

        // Turning the flag back on allows a later borrow. Disable is not a burn.
        vm.prank(address(alice));
        lm.updateLoanConfigEnabledStatus(configId, true);
        bob.borrow(configId, 200);
        assertEq(token.balanceOf(address(bob)), 600, "re-enabled config lends again");
        (, enabled, available) = lm.loanConfigs(configId);
        assertTrue(enabled);
        assertEq(available, 400);

        alice.disable(configId);
        uint256 reclaimed = alice.withdrawAvailable(configId);
        assertEq(reclaimed, 400, "unlent remainder returned");
        assertEq(token.balanceOf(address(alice)), 400);
        (, , available) = lm.loanConfigs(configId);
        assertEq(available, 0);
        assertEq(token.balanceOf(address(lm)), 0, "manager empty after withdraw");

        // Disabled before any borrow: the borrower is refused and the lender
        // takes the whole allocation back.
        uint256 halted = alice.createLoanConfig(1000);
        alice.disable(halted);
        assertEq(token.balanceOf(address(lm)), 1000);
        vm.expectRevert(bytes("config disabled"));
        bob.borrow(halted, 500);
        assertEq(token.balanceOf(address(bob)), 600, "rejected borrow added nothing");
        assertEq(lm.loanCounter(), 2, "still only the two honest loans");
        uint256 full = alice.withdrawAvailable(halted);
        assertEq(full, 1000, "disabled-before-borrow returns the allocation");
        assertEq(token.balanceOf(address(alice)), 1400);
        assertEq(token.balanceOf(address(lm)), 0);

        console2.log("honest borrow");
        console2.log(uint256(400));
        console2.log("reclaimed remainder");
        console2.log(reclaimed);
        console2.log("full reclaim");
        console2.log(full);
    }
}

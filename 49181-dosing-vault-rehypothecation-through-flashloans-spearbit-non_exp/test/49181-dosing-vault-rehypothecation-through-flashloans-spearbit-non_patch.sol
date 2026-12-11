// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AToken.handleRepayment sends the
// repaid underlying back into the rehypothecation vault after booking it, the reduction of
// the `_rebalance(0)` call Cod3x added to handleRepayment. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/49181-dosing-vault-rehypothecation-through-flashloans-spearbit-non.sol";

// Patch verification for finding 49181 (a repaid flash loan leaves the vault empty).
// The control (the vault is left empty on the original code) is the PoC's own test,
// test/49181-dosing-vault-rehypothecation-through-flashloans-spearbit-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract FlashRehypothecationPatchTest is Test {
    uint256 internal constant AMOUNT = 1000 ether;

    /// Same run, patched aToken: the repayment refills the vault, so the depositor's
    /// withdraw succeeds and the run's own check that it was blocked reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        Vault vault = e.vault();
        AToken aToken = e.aToken();

        vm.expectRevert(bytes("depositor withdrew from an empty vault"));
        e.run();

        // The run was rolled back: nothing is stuck on the aToken.
        assertEq(token.balanceOf(address(aToken)), 0, "nothing stuck on the aToken");
        assertEq(token.balanceOf(address(e)), 2 * AMOUNT, "run rolled back");

        // The same sequence the run performs, step by step, on the patched aToken.
        vm.startPrank(address(e));
        token.approve(address(vault), AMOUNT);
        vault.deposit(AMOUNT);
        aToken.noteLiquidity(AMOUNT);
        aToken.transferUnderlyingTo(address(e), AMOUNT);
        assertEq(token.balanceOf(address(vault)), 0, "flash loan pulled the vault");
        require(token.transfer(address(aToken), AMOUNT), "repay");
        aToken.handleRepayment(address(e), address(e), AMOUNT);

        assertEq(token.balanceOf(address(vault)), AMOUNT, "repayment refilled the vault");
        assertEq(token.balanceOf(address(aToken)), 0, "nothing stuck on the aToken");
        assertEq(aToken._underlyingAmount(), AMOUNT, "accounting recorded the repayment");

        uint256 before = token.balanceOf(address(e));
        vault.withdraw(AMOUNT);
        vm.stopPrank();
        assertEq(token.balanceOf(address(e)) - before, AMOUNT, "depositor withdrew 1000");
        assertEq(token.balanceOf(address(vault)), 0, "vault paid out the deposit");
        console2.log("depositor paid after a repaid flash loan");
        console2.log(token.balanceOf(address(e)) - before);
    }

    /// The patched aToken still serves flash loans: the borrower receives the funds,
    /// the accounted underlying drops and comes back, and a second flash loan can
    /// again be served from the refilled vault.
    function test_patched_flashLoansStillWork() public {
        MockToken token = new MockToken();
        Vault vault = new Vault(address(token));
        AToken aToken = new AToken(address(token), address(vault));
        vault.setAToken(address(aToken));

        address depositor = makeAddr("depositor");
        address borrower = makeAddr("borrower");
        token.mint(depositor, AMOUNT);
        token.mint(borrower, 10 ether); // flash-loan fee money, kept by the borrower here
        vm.startPrank(depositor);
        token.approve(address(vault), AMOUNT);
        vault.deposit(AMOUNT);
        vm.stopPrank();
        aToken.noteLiquidity(AMOUNT);

        for (uint256 i = 0; i < 2; i++) {
            assertEq(aToken.transferUnderlyingTo(borrower, 400 ether), 400 ether, "returned amount");
            assertEq(token.balanceOf(borrower), 410 ether, "borrower received 400");
            assertEq(aToken._underlyingAmount(), 600 ether, "accounted drops by 400");
            assertEq(token.balanceOf(address(vault)), 600 ether, "vault lent 400");

            vm.prank(borrower);
            require(token.transfer(address(aToken), 400 ether), "repay");
            aToken.handleRepayment(borrower, borrower, 400 ether);

            assertEq(aToken._underlyingAmount(), AMOUNT, "accounted back to 1000");
            assertEq(token.balanceOf(address(vault)), AMOUNT, "vault back to 1000");
            assertEq(token.balanceOf(address(aToken)), 0, "aToken holds no idle repayment");
        }

        vm.prank(depositor);
        vault.withdraw(AMOUNT);
        assertEq(token.balanceOf(depositor), AMOUNT, "depositor withdrew in full");
    }
}

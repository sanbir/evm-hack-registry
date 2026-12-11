// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LoanManager.increaseCollateral
// returns early when fAmount is 0, as Folks Finance shipped in commit cb55809
// ("fix: handle zero deposits and zero borrows"). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/61051-attacker-can-get-unlimited-loan-for-some-minimum-deposit-due.sol";

// Patch verification for finding 61051 (zero-fAmount deposits duplicate colPools entries).
// The control (8 ETH borrowed against 1 ETH on the original code) is the PoC's own test,
// test/61051-attacker-can-get-unlimited-loan-for-some-minimum-deposit-due_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61051PatchTest is Test {
    /// Same run, patched LoanManager: the ten 1 wei deposits no longer push pool 1, so after
    /// the 1 ETH deposit colPools holds one entry and the exploit's "dups" check fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LoanManager loans = e.loans();
        Token token = e.token();

        vm.expectRevert(bytes("dups"));
        e.run();

        // The run was rolled back: the pool keeps its 10 ETH, nothing borrowed.
        assertEq(token.balanceOf(address(loans)), 10 ether, "pool keeps 10 ETH");
        assertEq(token.balanceOf(address(e)), 1 ether + 10, "attacker keeps only its own stake");
        assertEq(loans.colLength(address(e)), 0, "no entries");
        assertEq(loans.lastEffective(), 0, "no borrow happened");

        // The same deposit sequence, made by the exploit contract without the run's checks:
        // one pool entry, collateral worth 0.75 ETH, the 8 ETH borrow fails.
        vm.startPrank(address(e));
        token.approve(address(loans), 1 ether + 10);
        for (uint256 i; i < 10; i++) {
            loans.deposit(1, 1);
            assertEq(loans.colLength(address(e)), 0, "dust deposit adds no entry");
        }
        loans.deposit(1, 1 ether);
        assertEq(loans.colLength(address(e)), 1, "one entry");
        assertEq(loans.getLoanLiquidity(address(e)).effectiveCollateralValue, 0.75 ether, "priced once");
        vm.expectRevert(bytes("health"));
        loans.borrow(8 ether);
        loans.borrow(0.75 ether);
        vm.stopPrank();

        assertEq(token.balanceOf(address(e)), 0.75 ether, "fair borrow only");
        assertEq(token.balanceOf(address(loans)), 10 ether - 0.75 ether + 1 ether + 10, "pool");
        console2.log("patched effective collateral (wei)");
        console2.log(loans.lastEffective());
    }

    /// Honest users: repeated deposits into the same pool keep one entry and add up, a
    /// second pool gets its own entry, and borrowing is capped at 0.75 of the collateral.
    function test_patched_depositsAndBorrowStillWork() public {
        Token token = new Token();
        LoanManager loans = new LoanManager(token);
        token.mint(address(loans), 10 ether);
        address user = address(0xBEEF);
        token.mint(user, 4 ether);

        vm.startPrank(user);
        token.approve(address(loans), 4 ether);
        loans.deposit(1, 2 ether);
        assertEq(loans.colLength(user), 1, "first deposit adds pool 1");
        loans.deposit(1, 1 ether);
        assertEq(loans.colLength(user), 1, "top-up keeps one entry");
        loans.deposit(2, 1 ether);
        assertEq(loans.colLength(user), 2, "second pool gets its own entry");
        assertEq(loans.getLoanLiquidity(user).effectiveCollateralValue, 3 ether, "4 ETH * 0.75");

        vm.expectRevert(bytes("health"));
        loans.borrow(3 ether + 1);
        loans.borrow(3 ether);
        vm.stopPrank();

        assertEq(token.balanceOf(user), 3 ether, "borrowed 3 ETH");
        assertEq(loans.lastEffective(), 3 ether, "effective collateral");
    }

    /// The PoC's own control path (one entry per pool) behaves the same on the patched code.
    function test_patched_controlRunStillWorks() public {
        Exploit e = new Exploit();
        e.runFixed();
        assertEq(e.loans().colLength(address(e)), 1, "once");
        assertEq(e.token().balanceOf(address(e)), 0.75 ether, "fair");
    }
}

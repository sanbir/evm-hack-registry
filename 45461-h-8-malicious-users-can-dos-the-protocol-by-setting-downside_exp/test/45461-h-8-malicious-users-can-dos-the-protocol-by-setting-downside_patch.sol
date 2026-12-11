// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CDS.updateDownsideProtected
// is restricted to the borrowing contract (onlyBorrowingContract, wired by the admin
// through setBorrowingContract, as in the real Autonomint CDS). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/45461-h-8-malicious-users-can-dos-the-protocol-by-setting-downside.sol";

// Patch verification for finding 45461 (Autonomint H-8, permissionless downsideProtected).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45461-h-8-malicious-users-can-dos-the-protocol-by-setting-downside_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45461PatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched CDS: the attacker's updateDownsideProtected(101 ether) reverts,
    /// which rolls back run(); downsideProtected stays 0 and the depositor can still exit.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CDS cds = e.cds();
        MockToken token = e.token();
        Depositor depositor = e.depositor();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("CDS: only borrowing"));
        e.run();

        assertEq(cds.downsideProtected(), 0, "downsideProtected not inflated");
        assertEq(token.balanceOf(address(depositor)), 100 ether, "depositor still holds 100");

        // The harm the attack aimed at does not happen: deposit and withdraw both work.
        depositor.deposit(cds, 100 ether);
        assertEq(token.balanceOf(address(cds)), 100 ether, "deposit accepted");
        depositor.withdraw(cds);
        assertEq(token.balanceOf(address(depositor)), 100 ether, "depositor withdrew all 100");
        assertEq(token.balanceOf(address(cds)), 0, "nothing frozen in CDS");
        console.log("patched: depositor balance after withdraw", token.balanceOf(address(depositor)));
    }

    /// A direct call from an outside account is rejected too, before and after a deposit.
    function test_patched_outsiderCannotSetDownside() public {
        MockToken token = new MockToken();
        CDS cds = new CDS(token, address(this));
        Depositor depositor = new Depositor();
        token.mint(address(depositor), 100 ether);
        depositor.approve(token, address(cds));
        depositor.deposit(cds, 100 ether);

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("CDS: only borrowing"));
        cds.updateDownsideProtected(uint128(101 ether));

        // Only the admin can wire the borrowing contract.
        vm.prank(ATTACKER);
        vm.expectRevert(bytes("CDS: only admin"));
        cds.setBorrowingContract(ATTACKER);

        assertEq(cds.downsideProtected(), 0, "unchanged");
        depositor.withdraw(cds);
        assertEq(token.balanceOf(address(depositor)), 100 ether, "depositor exits");
    }

    /// The legitimate flow still works: the borrowing contract (here this test contract,
    /// wired by the admin) books 40 of downside protection; the next withdraw nets it
    /// out of the deposit totals and the depositor still gets the full 100 back.
    function test_patched_borrowingCanUpdateDownside() public {
        MockToken token = new MockToken();
        CDS cds = new CDS(token, address(this));
        cds.setBorrowingContract(address(this));
        assertEq(cds.borrowing(), address(this), "borrowing wired");

        Depositor depositor = new Depositor();
        token.mint(address(depositor), 100 ether);
        depositor.approve(token, address(cds));
        depositor.deposit(cds, 100 ether);

        cds.updateDownsideProtected(uint128(40 ether));
        assertEq(cds.downsideProtected(), 40 ether, "borrowing booked 40");

        depositor.withdraw(cds);
        assertEq(cds.downsideProtected(), 0, "downside consumed");
        assertEq(cds.totalCdsDepositedAmount(), 60 ether, "total netted to 60");
        assertEq(cds.totalCdsDepositedAmountWithOptionFees(), 60 ether, "with-fees total netted to 60");
        assertEq(token.balanceOf(address(depositor)), 100 ether, "depositor withdrew 100");
    }
}

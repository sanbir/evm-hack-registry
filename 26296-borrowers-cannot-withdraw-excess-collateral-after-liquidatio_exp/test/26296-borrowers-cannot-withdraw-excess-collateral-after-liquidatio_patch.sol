// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TermRepoLocker.externalUnlockCollateral
// transfers when the repurchase obligation is 0, the change Term shipped for excess
// collateral after liquidation or default. Everything else is the vulnerable file,
// including TermRepoLockerFixed and Exploit.
import "../patch/src/test/26296-borrowers-cannot-withdraw-excess-collateral-after-liquidatio.sol";

// Patch verification for finding 26296 (excess collateral stuck once the loan is repaid).
// The control (the unlock reverts on the original code) is the PoC's own test,
// test/26296-borrowers-cannot-withdraw-excess-collateral-after-liquidatio_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding26296PatchTest is Test {
    uint256 internal constant EXCESS = 500 ether;

    /// Same run, patched locker: the unlock succeeds, so the exploit's check that
    /// it reverted fails and the 500 is not left in the locker.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken coll = e.coll();
        TermRepoLocker locker = e.locker();
        address borrower = e.borrower();

        assertEq(e.servicer().getBorrowerRepurchaseObligation(borrower), 0, "loan already repaid");
        assertEq(coll.balanceOf(address(locker)), 0, "locker starts empty");
        assertEq(coll.balanceOf(borrower), 0, "borrower starts empty");

        vm.expectRevert(bytes("unlock reverts"));
        e.run();

        // The run was rolled back, including the mint inside run().
        assertEq(coll.balanceOf(address(locker)), 0, "nothing stuck");
        assertEq(coll.balanceOf(borrower), 0, "borrower unpaid by the reverted run");
        assertEq(e.servicer().getBorrowerRepurchaseObligation(borrower), 0, "obligation still 0");

        // The same inputs run() uses, without its require that the unlock failed.
        coll.mint(address(locker), EXCESS);
        locker.externalUnlockCollateral(borrower, EXCESS);
        assertEq(coll.balanceOf(borrower), EXCESS, "borrower received 500");
        assertEq(coll.balanceOf(address(locker)), 0, "locker empty");
        console2.log("patched unlock to borrower");
        console2.log(coll.balanceOf(borrower));
        console2.log("left in locker");
        console2.log(coll.balanceOf(address(locker)));
    }

    /// A repaid borrower can take leftover collateral, including a partial amount.
    /// An open repurchase obligation can still unlock the requested amount.
    function test_patched_excessWithdrawsWhenRepaid() public {
        MockToken coll = new MockToken();
        Servicer servicer = new Servicer();
        Receiver repaid = new Receiver();
        TermRepoLocker locker = new TermRepoLocker(address(coll), address(servicer));

        servicer.setObligation(address(repaid), 0);
        coll.mint(address(locker), EXCESS);
        locker.externalUnlockCollateral(address(repaid), 200 ether);
        assertEq(coll.balanceOf(address(repaid)), 200 ether, "partial excess");
        assertEq(coll.balanceOf(address(locker)), 300 ether, "remainder stays");
        locker.externalUnlockCollateral(address(repaid), 300 ether);
        assertEq(coll.balanceOf(address(repaid)), EXCESS, "rest of the excess");
        assertEq(coll.balanceOf(address(locker)), 0, "locker empty");

        Receiver open = new Receiver();
        servicer.setObligation(address(open), 100 ether);
        coll.mint(address(locker), 80 ether);
        locker.externalUnlockCollateral(address(open), 40 ether);
        assertEq(coll.balanceOf(address(open)), 40 ether, "open loan still unlocks");
        assertEq(coll.balanceOf(address(locker)), 40 ether, "open loan remainder");
        assertEq(servicer.getBorrowerRepurchaseObligation(address(open)), 100 ether, "obligation unchanged");
        console2.log("repaid borrower");
        console2.log(coll.balanceOf(address(repaid)));
        console2.log("open loan unlock");
        console2.log(coll.balanceOf(address(open)));
    }
}

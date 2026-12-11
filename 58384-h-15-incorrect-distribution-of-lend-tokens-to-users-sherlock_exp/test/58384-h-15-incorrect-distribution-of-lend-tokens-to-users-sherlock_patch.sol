// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendStorage.handleBorrowCrossChainRequest
// calls distributeBorrowerLend before it writes the new principal into the collateral row,
// the order the Sherlock issue 773 mitigation asks for. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58384-h-15-incorrect-distribution-of-lend-tokens-to-users-sherlock.sol";

// Patch verification for finding 58384 (LEND rewards paid on a principal that includes the new borrow).
// The control (200 LEND minted on the original code) is the PoC's own test,
// test/58384-h-15-incorrect-distribution-of-lend-tokens-to-users-sherlock_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58384PatchTest is Test {
    address internal constant LTOKEN = address(0xBEEF);

    /// Same run, patched LendStorage: the reward is computed on the 100 that was open, so the
    /// exploit's check that it was paid 200 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendToken lend = e.lend();
        LendStorage book = e.book();
        assertEq(book.borrowWithInterest(address(e), LTOKEN), 100 ether, "setup: 100 open");

        vm.expectRevert(bytes("reward on the new principal"));
        e.run();

        // Rolled back: nothing minted, the row still holds the original 100.
        assertEq(lend.balanceOf(address(e)), 0, "no LEND minted");
        assertEq(lend.totalSupply(), 0, "supply 0");
        assertEq(book.borrowWithInterest(address(e), LTOKEN), 100 ether, "row unchanged");

        // The same handler call, outside the exploit's checks: 100 paid, then principal 200.
        uint256 paid = book.handleBorrowCrossChainRequest(address(e), LTOKEN, 100 ether);
        assertEq(paid, 100 ether, "paid on the open 100 only");
        assertEq(lend.balanceOf(address(e)), 100 ether, "100 LEND minted, not 200");
        assertEq(book.borrowWithInterest(address(e), LTOKEN), 200 ether, "new borrow still recorded");
        console2.log("patched LEND paid (wei)");
        console2.log(paid);
    }

    /// Repeated borrows through the patched handler: each one pays LEND on the principal that
    /// was open before it, and every new borrow is still added to the stored principal.
    function test_patched_repeatBorrowsPayOpenPrincipalAndRecordDebt() public {
        LendToken lend = new LendToken();
        LendStorage book = new LendStorage(lend);
        address user = address(0xA11CE);
        book.seed(user, LTOKEN, 100 ether);

        assertEq(book.handleBorrowCrossChainRequest(user, LTOKEN, 50 ether), 100 ether, "1st: paid on 100");
        assertEq(book.borrowWithInterest(user, LTOKEN), 150 ether, "1st: principal 150");

        assertEq(book.handleBorrowCrossChainRequest(user, LTOKEN, 25 ether), 150 ether, "2nd: paid on 150");
        assertEq(book.borrowWithInterest(user, LTOKEN), 175 ether, "2nd: principal 175");

        assertEq(lend.balanceOf(user), 250 ether, "100 + 150 LEND");
        (,, uint256 principle, uint256 idx,,) = book.collaterals(user, LTOKEN, 0);
        assertEq(principle, 175 ether, "stored principal");
        assertEq(idx, 1e18, "borrow index");

        // A borrower with no open row is paid nothing.
        assertEq(book.handleBorrowCrossChainRequest(address(0xB0B), LTOKEN, 10 ether), 0, "nothing open, nothing paid");
        assertEq(lend.balanceOf(address(0xB0B)), 0, "no LEND");
    }
}

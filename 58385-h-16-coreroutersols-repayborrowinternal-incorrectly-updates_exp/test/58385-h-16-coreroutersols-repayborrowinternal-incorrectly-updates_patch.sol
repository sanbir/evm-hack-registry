// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter.repayBorrowInternal
// updates the same-chain borrow record only when _isSameChain is true, as the Sherlock
// finding's mitigation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/58385-h-16-coreroutersols-repayborrowinternal-incorrectly-updates.sol";

// Patch verification for finding 58385 (a cross-chain repay deletes the same-chain debt).
// The control (the debt is erased on the original code) is the PoC's own test,
// test/58385-h-16-coreroutersols-repayborrowinternal-incorrectly-updates_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58385PatchTest is Test {
    /// Same run, patched router: the 100 cross-chain repayment no longer deletes the
    /// 1,000 same-chain debt, so the exploit's own check `sameDebt == 0` fails and the
    /// whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        CoreRouter router = e.router();

        vm.expectRevert(bytes("same-chain debt was kept"));
        e.run();

        // Rolled back: the borrower got nothing, no debt was booked or erased.
        assertEq(token.balanceOf(address(this)), 0, "borrower kept nothing");
        assertEq(router.sameChainDebt(address(e)), 0, "no debt booked");

        // The same sequence, step by step, against the patched router.
        token.mint(address(router), 2000 ether);
        router.borrow(address(this), 1000 ether);
        router.borrowForCrossChain(address(this), 100 ether);
        token.approve(address(router), 100 ether);
        router.repayBorrow(address(this), 100 ether, false);

        assertEq(router.crossChainDebt(address(this)), 0, "cross-chain loan repaid");
        assertEq(router.sameChainDebt(address(this)), 1000 ether, "same-chain debt of 1000 kept");
        assertTrue(router.borrowedAsset(address(this)), "same-chain borrow still listed");
        assertEq(token.balanceOf(address(this)), 1000 ether, "borrower holds the 1000 it still owes");
        console2.log("patched sameChainDebt after a 100 cross-chain repay");
        console2.log(router.sameChainDebt(address(this)));

        // The lenders can still collect it: repaying the same-chain loan clears it.
        token.approve(address(router), 1000 ether);
        router.repayBorrow(address(this), 1000 ether, true);
        assertEq(router.sameChainDebt(address(this)), 0, "same-chain debt repaid");
        assertEq(token.balanceOf(address(router)), 2000 ether, "pool made whole");
    }

    /// Same-chain repayments still work (partial, then full), and a partial cross-chain
    /// repay reduces only the cross-chain record.
    function test_patched_repaymentsUpdateTheRightRecord() public {
        Token token = new Token("LEND");
        CoreRouter router = new CoreRouter(token);
        token.mint(address(router), 2000 ether);

        router.borrow(address(this), 1000 ether);
        router.borrowForCrossChain(address(this), 100 ether);
        token.approve(address(router), type(uint256).max);

        router.repayBorrow(address(this), 30 ether, false);
        assertEq(router.crossChainDebt(address(this)), 70 ether, "partial cross-chain repay");
        assertEq(router.sameChainDebt(address(this)), 1000 ether, "same-chain untouched");

        router.repayBorrow(address(this), 400 ether, true);
        assertEq(router.sameChainDebt(address(this)), 600 ether, "partial same-chain repay");
        assertEq(router.crossChainDebt(address(this)), 70 ether, "cross-chain untouched");
        assertTrue(router.borrowedAsset(address(this)), "still borrowing");

        router.repayBorrow(address(this), 600 ether, true);
        assertEq(router.sameChainDebt(address(this)), 0, "same-chain repaid in full");
        assertFalse(router.borrowedAsset(address(this)), "asset delisted after full same-chain repay");

        router.repayBorrow(address(this), 70 ether, false);
        assertEq(router.crossChainDebt(address(this)), 0, "cross-chain repaid in full");
        assertEq(token.balanceOf(address(router)), 2000 ether, "pool made whole");
        assertEq(token.balanceOf(address(this)), 0, "borrower returned everything");
    }
}

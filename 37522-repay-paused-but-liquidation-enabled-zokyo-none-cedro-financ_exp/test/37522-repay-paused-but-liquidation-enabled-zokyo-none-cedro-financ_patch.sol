// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.liquidate() reverts
// "repay paused" while repay is blocked for the position (repayPause[id] or the global
// protocolPause), as Zokyo recommends. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/37522-repay-paused-but-liquidation-enabled-zokyo-none-cedro-financ.sol";

// Patch verification for finding 37522 (Cedro Finance: repay paused, liquidation open).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/37522-repay-paused-but-liquidation-enabled-zokyo-none-cedro-financ_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37522PatchTest is Test {
    bytes32 internal constant ID = bytes32("loan");

    /// Same run, patched Pool: repay is paused, so liquidate reverts and the whole run
    /// (seed, pause, failed repay, liquidation) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Pool pool = e.pool();
        Token col = e.col();

        vm.expectRevert(bytes("repay paused"));
        e.run();

        assertEq(e.seized(), 0, "nothing seized");
        assertEq(col.balanceOf(address(e)), 0, "liquidator got no collateral");
        assertEq(pool.collateralOf(ID), 0, "run rolled back: position never seeded");
        assertEq(e.debtToken().balanceOf(address(e.borrower())), 0, "run rolled back: borrower not funded");
    }

    /// The patch on its own: with the position seeded, underwater and repay paused,
    /// liquidate reverts and the borrower keeps all 100 collateral.
    function test_patched_liquidationPausedWithRepay() public {
        (Token col,, Pool pool, Borrower borrower) = _market();
        pool.seed(ID, address(borrower), 100 ether, 90 ether);
        pool.setRepayPause(ID, true);
        borrower.fundAndApprove(20 ether);
        assertFalse(borrower.tryRepay(ID, 20 ether), "repay is paused");

        vm.expectRevert(bytes("repay paused"));
        pool.liquidate(ID);

        assertEq(pool.collateralOf(ID), 100 ether, "position keeps 100 collateral");
        assertEq(pool.debtOf(ID), 90 ether, "debt unchanged");
        assertEq(col.balanceOf(address(pool)), 100 ether, "pool still holds 100 collateral");
        assertEq(col.balanceOf(address(this)), 0, "liquidator got nothing");

        // Same with the global pause: repayRequest reverts ProtocolPaused, so liquidate
        // must not run either. protocolPause has no setter; it is packed after owner in slot 3.
        pool.setRepayPause(ID, false);
        bytes32 slot3 = vm.load(address(pool), bytes32(uint256(3)));
        vm.store(address(pool), bytes32(uint256(3)), slot3 | bytes32(uint256(1) << 160));
        assertTrue(pool.protocolPause(), "global pause on");
        assertEq(pool.owner(), address(this), "owner preserved");
        vm.expectRevert(bytes("repay paused"));
        pool.liquidate(ID);
        assertEq(pool.collateralOf(ID), 100 ether, "still 100 collateral");
    }

    /// Liquidation still works when repay is open: an underwater position is liquidated
    /// for debt + 10%, and once repay is unpaused the borrower can cure the loan.
    function test_patched_liquidationAndRepayStillWork() public {
        (Token col,, Pool pool, Borrower borrower) = _market();

        // Underwater, repay open: liquidation proceeds as before.
        pool.seed(ID, address(borrower), 100 ether, 90 ether);
        assertEq(pool.liquidate(ID), 99 ether, "99 seized");
        assertEq(col.balanceOf(address(this)), 99 ether, "liquidator paid 99");
        assertEq(pool.collateralOf(ID), 1 ether, "1 collateral left");
        assertEq(pool.debtOf(ID), 0, "debt cleared");

        // Pause then unpause repay: the borrower repays 20 and the position is healthy.
        bytes32 id2 = bytes32("loan2");
        pool.seed(id2, address(borrower), 100 ether, 90 ether);
        pool.setRepayPause(id2, true);
        pool.setRepayPause(id2, false);
        borrower.fundAndApprove(20 ether);
        assertTrue(borrower.tryRepay(id2, 20 ether), "repay succeeds once unpaused");
        assertEq(pool.debtOf(id2), 70 ether, "debt 70");
        vm.expectRevert(bytes("healthy"));
        pool.liquidate(id2);
        assertEq(pool.collateralOf(id2), 100 ether, "all 100 collateral kept");
    }

    function _market() internal returns (Token col, Token debt, Pool pool, Borrower borrower) {
        col = new Token();
        debt = new Token();
        pool = new Pool(col, debt);
        borrower = new Borrower(debt, pool);
    }
}

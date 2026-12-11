// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PosManagerVuln.updatePosDebtShares
// only adds interest when debtAmtCurrent > lastDebtAmt, the fix INIT Capital shipped in
// PosManager.updatePosDebtShares. Everything else is byte-for-byte the vulnerable file,
// including the MockLendingPool and the Exploit with the attack it runs.
import "../patch/src/test/29589-h-01-liquidations-can-be-prevented-by-frontrunning-and-liqui.sol";

// Patch verification for finding 29589 (INIT Capital H-01, liquidation blocked by a 1-share
// front-run). The control (the attack succeeds on the original code) is the PoC's own test,
// test/29589-h-01-liquidations-can-be-prevented-by-frontrunning-and-liqui_exp.sol.
//
// Run offline: forge test --offline -vv
contract FrontrunLiquidationPatchTest is Test {
    uint constant POS_ID = 1;

    /// Same attack, patched PosManager: the honest liquidation after the 1-share front-run
    /// no longer underflows, so the Exploit's own "harm demonstrated" check reverts.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockLendingPool pool = exploit.pool();
        PosManagerVuln pm = exploit.posManager();

        vm.expectRevert(bytes("harm not demonstrated: liquidation was NOT blocked"));
        exploit.run();

        // Replay the attack's steps one by one (same calls, same order, same amounts) to
        // assert the victim-side state: the honest liquidation of the remaining 999,999
        // shares goes through and the position is closed.
        pm.updatePosDebtShares(POS_ID, address(pool), int(uint(1_000_000)));
        pool.borrow(1_000_000);
        pool.accrueInterest(100_000);
        pm.updatePosDebtShares(POS_ID, address(pool), -int(uint(1))); // front-run: 1-share self-liquidation
        pool.repay(1);
        (uint128 interestAfterFrontrun, uint128 lastDebtAfterFrontrun) = pm.borrExtraInfos(POS_ID, address(pool));
        assertEq(interestAfterFrontrun, 100_000, "front-run books the accrued interest");
        assertEq(lastDebtAfterFrontrun, 1_099_999, "snapshot taken at the pre-repay ratio");
        assertEq(pool.debtShareToAmtStored(999_999), 1_099_998, "remaining shares now worth 1 wei less");

        // Honest liquidation: the same low-level call the Exploit makes. It now succeeds.
        (bool ok,) = address(pm).call(
            abi.encodeWithSelector(pm.updatePosDebtShares.selector, POS_ID, address(pool), -int(uint(999_999)))
        );
        assertTrue(ok, "honest liquidation goes through");
        pool.repay(999_999);

        assertEq(pm.debtShares(POS_ID, address(pool)), 0, "position fully liquidated");
        assertEq(pool.totalDebtShares(), 0, "pool debt shares cleared");
        (uint128 totalInterest, uint128 lastDebtAmt) = pm.borrExtraInfos(POS_ID, address(pool));
        assertEq(totalInterest, 100_000, "no interest added for the 1 wei drop, none lost");
        assertEq(lastDebtAmt, 0, "snapshot reset with the closed position");
    }

    /// Interest accounting still works: interest accrued between updates is booked into
    /// totalInterest, across a partial repay and further accrual, and a full repay closes it.
    function test_patched_interestAccountingStillWorks() public {
        MockLendingPool pool = new MockLendingPool();
        PosManagerVuln pm = new PosManagerVuln();

        pm.updatePosDebtShares(POS_ID, address(pool), int(uint(1_000_000)));
        pool.borrow(1_000_000);
        (uint128 interest0, uint128 last0) = pm.borrExtraInfos(POS_ID, address(pool));
        assertEq(interest0, 0, "no interest at open");
        assertEq(last0, 1_000_000, "first borrower: snapshot == amount");

        pool.accrueInterest(100_000);
        pm.updatePosDebtShares(POS_ID, address(pool), -int(uint(400_000))); // partial repay
        pool.repay(400_000);
        (uint128 interest1, uint128 last1) = pm.borrExtraInfos(POS_ID, address(pool));
        assertEq(interest1, 100_000, "10% interest booked on the partial repay");
        assertEq(last1, 660_000, "snapshot of the remaining 600,000 shares");

        pool.accrueInterest(66_000); // another 10% on the remaining debt
        pm.updatePosDebtShares(POS_ID, address(pool), -int(uint(600_000))); // full repay
        pool.repay(600_000);
        (uint128 interest2,) = pm.borrExtraInfos(POS_ID, address(pool));
        assertEq(interest2, 166_000, "second accrual booked too");
        assertEq(pm.debtShares(POS_ID, address(pool)), 0, "position closed");
        assertEq(pool.totalDebt(), 0, "pool debt repaid");
    }

    /// A direct full liquidation (no front-run) behaves exactly as on the original code.
    function test_patched_directFullLiquidation() public {
        MockLendingPool pool = new MockLendingPool();
        PosManagerVuln pm = new PosManagerVuln();
        pm.updatePosDebtShares(POS_ID, address(pool), int(uint(1_000_000)));
        pool.borrow(1_000_000);
        pool.accrueInterest(100_000);
        pm.updatePosDebtShares(POS_ID, address(pool), -int(uint(1_000_000)));
        assertEq(pool.repay(1_000_000), 1_100_000, "liquidator repays debt plus interest");
        assertEq(pm.debtShares(POS_ID, address(pool)), 0, "position fully liquidated");
        (uint128 totalInterest,) = pm.borrExtraInfos(POS_ID, address(pool));
        assertEq(totalInterest, 100_000, "interest booked");
    }
}

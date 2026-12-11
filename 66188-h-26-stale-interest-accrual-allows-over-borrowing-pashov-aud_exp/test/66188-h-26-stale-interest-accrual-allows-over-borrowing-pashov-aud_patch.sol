// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LendingPool._borrow calls
// updateReserveState() before _validateBorrow(), as Pashov's H-26 recommendation asks.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/66188-h-26-stale-interest-accrual-allows-over-borrowing-pashov-aud.sol";

// Patch verification for finding 66188 (Regnum Aurum H-26: borrow checked on a stale usage index).
// The control (the over-borrow succeeds on the original code) is the PoC's own test,
// test/66188-h-26-stale-interest-accrual-allows-over-borrowing-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66188PatchTest is Test {
    /// Same attack, patched pool: interest accrues first, the 99 ether of scaled debt is
    /// worth 104.99... ether, so the 1 ether borrow fails the collateral check.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendingPool pool = e.pool();
        Asset asset = e.asset();
        assertEq(pool.getPositionDebt(address(e)), 99 ether, "setup: stale debt 99");
        assertEq(asset.balanceOf(address(pool)), 10 ether, "setup: pool liquidity");

        vm.expectRevert(bytes("NotEnoughCollateralToBorrow"));
        e.run();

        // Nothing was borrowed: the pool keeps its liquidity and no debt was added.
        assertEq(asset.balanceOf(address(e)), 0, "borrower got nothing");
        assertEq(asset.balanceOf(address(pool)), 10 ether, "pool liquidity intact");
        assertEq(pool.scaledDebt(address(e)), 99 ether, "no new scaled debt");
        assertEq(pool.borrowed(), 0, "no borrow recorded");
        assertEq(e.debtAfter(), 0, "run rolled back");

        // What the patched check saw: the accrued debt of the same position.
        pool.updateReserveState();
        uint256 accrued = pool.getPositionDebt(address(e));
        assertEq(pool.usageIndex(), 1060606060606060606, "index after one second");
        assertGt(accrued + 1 ether, pool.maxDebt(), "accrued debt + 1 is above the cap");
        console2.log("accrued debt the patched check uses");
        console2.log(accrued);
    }

    /// An honest borrower with room under the cap still borrows, and the limit is the
    /// accrued debt: borrowing exactly up to the cap works, one wei more reverts.
    function test_patched_borrowWithinAccruedCapWorks() public {
        Asset asset = new Asset();
        LendingPool pool = new LendingPool(asset);
        asset.mint(address(pool), 100 ether);
        pool.setScaledDebt(address(this), 50 ether);
        assertEq(pool.getPositionDebt(address(this)), 50 ether, "stale debt 50");

        // A normal borrow: interest accrues, then the check passes on the updated debt.
        pool._borrow(1 ether);
        assertEq(asset.balanceOf(address(this)), 1 ether, "borrowed 1");
        assertEq(pool.usageIndex(), 1060606060606060606, "accrued before the borrow");
        assertEq(pool.lastUpdateTimestamp(), block.timestamp, "timestamp updated");
        assertEq(pool.scaledDebt(address(this)), 50 ether + uint256(1 ether) * 1e18 / 1060606060606060606, "scaled");
        uint256 debt = pool.getPositionDebt(address(this));
        assertLe(debt, pool.maxDebt(), "under the cap");
        console2.log("debt after honest borrow");
        console2.log(debt);

        // In the same block (no further accrual) the remaining room can be borrowed...
        uint256 room = pool.maxDebt() - debt;
        vm.expectRevert(bytes("NotEnoughCollateralToBorrow"));
        pool._borrow(room + 1);
        pool._borrow(room);
        assertLe(pool.getPositionDebt(address(this)), pool.maxDebt(), "at most the cap");

        // ...and once a second passes, interest pushes the debt over the cap, so a further
        // borrow is refused on the accrued value even though the stored index is stale.
        vm.warp(block.timestamp + 1);
        vm.expectRevert(bytes("NotEnoughCollateralToBorrow"));
        pool._borrow(1);
    }
}

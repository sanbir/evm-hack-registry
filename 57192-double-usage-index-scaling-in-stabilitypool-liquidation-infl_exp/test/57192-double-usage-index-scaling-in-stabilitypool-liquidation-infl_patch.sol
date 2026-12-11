// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StabilityPool.liquidateBorrower
// compares the pool balance to getUserDebt once, instead of rayMul-ing that already
// index-scaled debt by getNormalizedDebt a second time. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57192-double-usage-index-scaling-in-stabilitypool-liquidation-infl.sol";

// Patch verification for finding 57192 (double usage-index scaling in liquidateBorrower).
// The control (the liquidation reverts on the original code) is the PoC's own test,
// test/57192-double-usage-index-scaling-in-stabilitypool-liquidation-infl_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57192PatchTest is Test {
    uint256 internal constant INDEX = 1410226029899202994928355252;
    uint256 internal constant ACTUAL_DEBT = 70511301494960149746417; // 50000e18 * INDEX / 1e27

    /// Same run, patched pool: the liquidation no longer reverts, so the run's check that
    /// it reverted fails. Then the same liquidation, called directly, seizes the NFT.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StabilityPool pool = e.pool();
        Collateral collateral = e.collateral();
        address borrower = e.borrower();

        vm.expectRevert(bytes("reverted"));
        e.run();

        // The same state: 50000 principal at the post-year index, 80000 crvUSD in the pool.
        assertEq(e.lendingPool().getUserDebt(borrower), ACTUAL_DEBT, "actual debt");
        assertEq(e.crv().balanceOf(address(pool)), 80_000 ether, "pool balance");
        assertEq(collateral.ownerOf(1), borrower, "borrower owns nft before");

        // The liquidation the vulnerable pool refused now goes through.
        pool.liquidateBorrower(borrower);
        assertTrue(pool.seized(), "seized");
        assertEq(collateral.ownerOf(1), address(pool), "pool holds nft");
        assertEq(pool.lastUserDebt(), ACTUAL_DEBT, "debt read once");
        assertEq(pool.lastScaled(), ACTUAL_DEBT, "checked against the debt, not debt * index");
        console2.log("patched required balance");
        console2.log(pool.lastScaled());
    }

    /// The balance check still protects the pool: it reverts when the pool cannot cover the
    /// real (once-scaled) debt and passes when the balance equals it exactly.
    function test_patched_balanceCheckUsesActualDebt() public {
        address borrower = address(0xB0B);
        CrvUsd crv = new CrvUsd();
        Collateral collateral = new Collateral();
        LendingPool lending = new LendingPool();
        StabilityPool pool = new StabilityPool(crv, lending, collateral);
        lending.setNormalizedDebt(INDEX);
        lending.setPrincipal(borrower, 50_000 ether);
        collateral.mint(borrower, 1);

        // One wei short of the real debt: still InsufficientBalance, nothing seized.
        crv.mint(address(pool), ACTUAL_DEBT - 1);
        vm.expectRevert(InsufficientBalance.selector);
        pool.liquidateBorrower(borrower);
        assertFalse(pool.seized(), "not seized when short");
        assertEq(collateral.ownerOf(1), borrower, "borrower keeps nft when short");

        // Exactly the real debt: the liquidation succeeds.
        crv.mint(address(pool), 1);
        pool.liquidateBorrower(borrower);
        assertTrue(pool.seized(), "seized");
        assertEq(collateral.ownerOf(1), address(pool), "pool holds nft");
        assertEq(pool.lastScaled(), ACTUAL_DEBT, "required balance is the actual debt");

        // At index 1.0 the required balance is the principal itself.
        LendingPool lending2 = new LendingPool();
        Collateral collateral2 = new Collateral();
        StabilityPool pool2 = new StabilityPool(crv, lending2, collateral2);
        lending2.setPrincipal(borrower, 50_000 ether);
        collateral2.mint(borrower, 1);
        crv.mint(address(pool2), 50_000 ether);
        pool2.liquidateBorrower(borrower);
        assertEq(pool2.lastScaled(), 50_000 ether, "index 1.0: principal");
        assertTrue(pool2.seized(), "seized at index 1.0");
    }
}

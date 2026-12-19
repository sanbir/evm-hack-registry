// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): executeMintToTreasury
// subtracts amountToMint from underlyingBalance and does not touch supplyShares,
// as Sherlock issue 375 recommends. Everything else is the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/41819-h-9-function-executeminttotreasury-will-incorrectly-reduce-t.sol";

// Patch verification for finding 41819 (executeMintToTreasury burns supply shares nobody holds).
// The control (Bob's withdraw reverts on the original code) is the PoC's own test,
// test/41819-h-9-function-executeminttotreasury-will-incorrectly-reduce-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41819PatchTest is Test {
    /// Same run, patched pool: Bob's withdraw succeeds, so the run's check that it
    /// reverted fails and the seeded balances are unchanged. On that same pool the
    /// patched mint then lets both suppliers exit.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PoolLogic pool = e.pool();
        Asset asset = e.asset();

        assertEq(pool.supplyShares(), 200, "seeded shares");
        assertEq(pool.supplyBal(address(e)), 100, "bob seeded");
        assertEq(pool.supplyBal(address(e.alice())), 100, "alice seeded");
        assertEq(asset.balanceOf(address(pool)), 250, "pool seeded with 250");
        assertFalse(pool.useFix(), "exploit still deploys with useFix false");

        vm.expectRevert(bytes("bob withdraw reverted"));
        e.run();

        // The run rolled back at its own require. Nothing was paid out.
        assertEq(pool.supplyShares(), 200, "shares unchanged");
        assertEq(pool.supplyBal(address(e)), 100, "bob still holds 100");
        assertEq(pool.supplyBal(address(e.alice())), 100, "alice still holds 100");
        assertEq(asset.balanceOf(address(pool)), 250, "pool still holds 250");
        assertEq(asset.balanceOf(address(e.treasury())), 0, "treasury received nothing");
        assertEq(asset.balanceOf(address(e.alice())), 0, "alice was not paid");
        assertEq(asset.balanceOf(address(e)), 0, "bob was not paid");
        assertFalse(e.bobReverted(), "flag not stored");
        (uint256 shares, uint256 underlying) = pool.totalSupply();
        assertEq(shares, 200, "supplyShares");
        assertEq(underlying, 250, "underlying still 250");
        console2.log("rolled back pool balance", asset.balanceOf(address(pool)));

        // Same seeded pool. The patched mint debits underlying, not shares, and Bob exits.
        pool.executeMintToTreasury(address(e.treasury()));
        assertEq(pool.supplyShares(), 200, "shares not burned");
        assertEq(pool.accruedToTreasuryShares(), 0, "accrual cleared");
        (, underlying) = pool.totalSupply();
        assertEq(underlying, 200, "underlying debited by 50");
        assertEq(asset.balanceOf(address(e.treasury())), 50, "treasury received 50");
        assertEq(asset.balanceOf(address(pool)), 200, "pool holds 200");

        pool.withdraw(address(e.alice()), 100);
        pool.withdraw(address(e), 100);
        assertEq(asset.balanceOf(address(e.alice())), 100, "alice received 100");
        assertEq(asset.balanceOf(address(e)), 100, "bob received 100");
        assertEq(asset.balanceOf(address(pool)), 0, "pool empty");
        assertEq(pool.supplyShares(), 0, "shares cleared");
        assertEq(pool.supplyBal(address(e)), 0, "bob shares cleared");
        (, underlying) = pool.totalSupply();
        assertEq(underlying, 0, "underlying cleared");
        console2.log("bob received", asset.balanceOf(address(e)));
        console2.log("pool left", asset.balanceOf(address(pool)));
        console2.log("supplyShares", pool.supplyShares());
    }

    /// Honest mint then withdraw. useFix true and false both debit underlyingBalance.
    /// A second mint with nothing accrued does not debit again. With no accrual the
    /// mint is a no-op and both suppliers still exit.
    function test_patched_suppliersWithdrawAfterMint() public {
        _bothExit(false);
        _bothExit(true);

        Asset asset = new Asset();
        Sink alice = new Sink();
        Sink bob = new Sink();
        Sink treasury = new Sink();
        PoolLogic pool = new PoolLogic(asset, false);
        asset.mint(address(this), 200);
        asset.approve(address(pool), 200);
        pool.seed(address(alice), address(bob), 100, 100, 0, 200);

        pool.executeMintToTreasury(address(treasury));
        assertEq(pool.supplyShares(), 200, "no accrual: shares untouched");
        assertEq(pool.accruedToTreasuryShares(), 0, "no accrual");
        (, uint256 underlying) = pool.totalSupply();
        assertEq(underlying, 200, "no accrual: underlying untouched");
        assertEq(asset.balanceOf(address(treasury)), 0, "treasury empty");
        assertEq(asset.balanceOf(address(pool)), 200, "pool still holds 200");

        pool.withdraw(address(alice), 100);
        pool.withdraw(address(bob), 100);
        assertEq(asset.balanceOf(address(alice)), 100, "alice paid");
        assertEq(asset.balanceOf(address(bob)), 100, "bob paid");
        assertEq(asset.balanceOf(address(pool)), 0, "pool empty");
        assertEq(pool.supplyShares(), 0, "shares cleared");
        (, underlying) = pool.totalSupply();
        assertEq(underlying, 0, "underlying cleared");
    }

    function _bothExit(bool useFix) internal {
        Asset asset = new Asset();
        Sink alice = new Sink();
        Sink bob = new Sink();
        Sink treasury = new Sink();
        PoolLogic pool = new PoolLogic(asset, useFix);
        asset.mint(address(this), 250);
        asset.approve(address(pool), 250);
        pool.seed(address(alice), address(bob), 100, 100, 50, 250);

        pool.executeMintToTreasury(address(treasury));
        assertEq(pool.accruedToTreasuryShares(), 0, "accrual cleared");
        assertEq(pool.supplyShares(), 200, "shares not burned");
        (uint256 shares, uint256 underlying) = pool.totalSupply();
        assertEq(shares, 200, "supplyShares");
        assertEq(underlying, 200, "underlying debited by 50");
        assertEq(asset.balanceOf(address(treasury)), 50, "treasury received 50");
        assertEq(asset.balanceOf(address(pool)), 200, "pool holds 200");
        assertEq(pool.useFix(), useFix, "flag stored");

        pool.executeMintToTreasury(address(treasury));
        (, underlying) = pool.totalSupply();
        assertEq(underlying, 200, "second mint is a no-op");
        assertEq(pool.supplyShares(), 200, "second mint leaves shares");
        assertEq(asset.balanceOf(address(treasury)), 50, "treasury unchanged");

        pool.withdraw(address(alice), 100);
        assertEq(pool.supplyShares(), 100, "alice burned 100");
        assertEq(asset.balanceOf(address(alice)), 100, "alice paid");
        assertEq(asset.balanceOf(address(pool)), 100, "pool holds 100");
        pool.withdraw(address(bob), 40);
        assertEq(pool.supplyBal(address(bob)), 60, "partial balance");
        assertEq(pool.supplyShares(), 60, "partial shares");
        pool.withdraw(address(bob), 60);
        assertEq(asset.balanceOf(address(bob)), 100, "bob paid 100");
        assertEq(asset.balanceOf(address(pool)), 0, "pool empty");
        assertEq(pool.supplyShares(), 0, "no shares left");
        assertEq(pool.supplyBal(address(alice)), 0, "alice shares cleared");
        assertEq(pool.supplyBal(address(bob)), 0, "bob shares cleared");
        (, underlying) = pool.totalSupply();
        assertEq(underlying, 0, "underlying cleared");
    }
}

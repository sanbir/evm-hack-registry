// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LpPool.getPoolIntValue adds
// openFundingFee to amount + unsettledAmount + unPnl, as the Sherlock H-3 recommendation
// asks ("add the net funding fee to the pool value"). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    Asset,
    LpPool,
    ExistingLp
} from "../patch/src/test/34765-h-3-pool-value-does-not-consider-the-open-funding-fees-sherl.sol";

// Patch verification for finding 34765 (ELFI getPoolIntValue ignores open funding).
// The control (the sandwich profits on the original code) is the PoC's own test,
// test/34765-h-3-pool-value-does-not-consider-the-open-funding-fees-sherl_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding34765PatchTest is Test {
    /// Same run, patched pool: the quote already includes the 1000 BASE of open funding,
    /// so the exploit's check that it got the low 1e18 price fails and nothing moves.
    /// Replaying the deposit / realize / withdraw steps on the same pool returns exactly
    /// the deposit: there is no spike to capture.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LpPool pool = e.pool();
        Asset asset = e.asset();
        uint256 quoted = pool.sharePrice();
        assertEq(quoted, 2e18, "quote includes open funding");

        vm.expectRevert(bytes("quoted price"));
        e.run();

        // The run was rolled back: no shares minted, the pool keeps its cash and its receivable.
        assertEq(asset.balanceOf(address(e)), 1000e18, "exploit still holds its 1000 BASE");
        assertEq(asset.balanceOf(address(pool)), 1000e18, "pool cash intact");
        assertEq(pool.totalSupply(), 1000e18, "no shares minted");
        assertEq(pool.sharesOf(address(e)), 0, "exploit has no shares");
        assertEq(pool.openFundingFee(), 1000e18, "funding still owed to the pool");

        // The same sandwich, done by hand on the same pool: deposit 1000, realize, withdraw.
        asset.mint(address(this), 1000e18);
        asset.approve(address(pool), 1000e18);
        uint256 shares = pool.deposit(1000e18);
        assertEq(shares, 500e18, "mints the fair 500 shares");
        pool.realizeFunding();
        uint256 out = pool.withdraw(shares);
        assertEq(out, 1000e18, "withdraws exactly the deposit");
        assertEq(asset.balanceOf(address(this)), 1000e18, "no profit");

        // The existing LP's 1000 shares now carry the whole 2000 BASE (cash + realized funding).
        assertEq(pool.totalSupply(), 1000e18, "only the LP's shares remain");
        assertEq(pool.sharesOf(e.lp()), 1000e18, "LP shares untouched");
        assertEq(uint256(pool.getPoolIntValue()), 2000e18, "LP keeps its funding");
        emit log_named_uint("patched quoted price", quoted);
        emit log_named_uint("patched sandwich withdraw", out);
    }

    /// Realizing the funding no longer moves the share price: the value counts the
    /// receivable before and the settled amount after, once each time.
    function test_patched_realizeFundingKeepsSharePrice() public {
        Asset asset = new Asset();
        address lp = address(new ExistingLp());
        LpPool pool = new LpPool(address(asset), lp, 1000e18, 1000e18);
        asset.mint(address(pool), 1000e18);

        assertEq(uint256(pool.getPoolIntValue()), 2000e18, "cash 1000 + funding 1000");
        assertEq(pool.sharePrice(), 2e18, "price before realize");
        pool.realizeFunding();
        assertEq(pool.openFundingFee(), 0, "funding moved");
        assertEq(pool.unsettledAmount(), 1000e18, "into unsettledAmount");
        assertEq(uint256(pool.getPoolIntValue()), 2000e18, "value unchanged, not double counted");
        assertEq(pool.sharePrice(), 2e18, "price after realize");
    }

    /// With no open funding the pool behaves as before: an honest deposit at price 1e18
    /// mints 1:1 and redeems 1:1.
    function test_patched_depositWithdrawWithoutFunding() public {
        Asset asset = new Asset();
        address lp = address(new ExistingLp());
        LpPool pool = new LpPool(address(asset), lp, 1000e18, 0);
        asset.mint(address(pool), 1000e18);
        asset.mint(address(this), 400e18);

        assertEq(pool.sharePrice(), 1e18, "no funding: price 1e18");
        asset.approve(address(pool), 400e18);
        uint256 shares = pool.deposit(400e18);
        assertEq(shares, 400e18, "1:1 mint");
        assertEq(uint256(pool.getPoolIntValue()), 1400e18, "value grows by the deposit");
        uint256 out = pool.withdraw(shares);
        assertEq(out, 400e18, "1:1 redeem");
        assertEq(asset.balanceOf(address(this)), 400e18, "honest user whole");
        assertEq(asset.balanceOf(address(pool)), 1000e18, "pool back to its cash");
    }
}

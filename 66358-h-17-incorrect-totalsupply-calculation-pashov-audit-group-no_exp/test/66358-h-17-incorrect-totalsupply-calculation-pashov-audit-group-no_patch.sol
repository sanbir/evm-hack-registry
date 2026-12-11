// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RToken keeps a running sum of
// normalized shares (each principal divided by its entry index) and totalSupply rayMuls that
// sum by the current index, instead of rayMul'ing the raw principal supply. This is the
// Pashov recommendation ("normalize our share"). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/66358-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no.sol";

// Patch verification for finding 66358 (Regnum Aurum H-17, RToken.totalSupply).
// The control (the borrower takes the 100e18 gap on the original code) is the PoC's own test,
// test/66358-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66358PatchTest is Test {
    /// Same run, patched RToken: totalSupply reports the 300e18 of fair claims, the
    /// borrower's gap is 0, and the run's check that supply reads 400e18 reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        LendingPoolBorrow book = e.book();
        assertEq(asset.balanceOf(address(book)), 300e18, "setup: pool holds the fair claims");

        vm.expectRevert(bytes("supply"));
        e.run();

        // Rolled back: the pool keeps all 300e18 and the exploit holds nothing.
        assertEq(asset.balanceOf(address(book)), 300e18, "pool intact");
        assertEq(asset.balanceOf(address(e)), 0, "nothing taken");
        assertEq(e.taken(), 0, "taken stays 0");

        // The same state built by hand: the borrower now finds no gap to take.
        RToken rToken = e.rToken();
        LendingPool pool = e.pool();
        vm.startPrank(address(e));
        rToken.mintPrincipal(address(0xA11CE), 100e18, 1e27);
        rToken.mintPrincipal(address(0xB0B), 100e18, 2e27);
        pool.setIncome(2e27);
        book.borrowInflated();
        vm.stopPrank();
        assertEq(rToken.totalSupply(), 300e18, "supply = fair claims");
        assertEq(rToken.fairClaims(), 300e18, "fair claims");
        assertEq(asset.balanceOf(address(e)), 0, "gap is 0, nothing transferred");
        assertEq(asset.balanceOf(address(book)), 300e18, "pool keeps 300e18");
        console2.log("patched totalSupply", rToken.totalSupply());
        console2.log("fairClaims", rToken.fairClaims());
    }

    /// The patched totalSupply tracks the sum of per-lender claims as the index moves:
    /// a single lender grows with the index, and a second lender entering later is counted
    /// at its own entry index.
    function test_patched_totalSupplyTracksFairClaims() public {
        LendingPool pool = new LendingPool();
        RToken rToken = new RToken(pool);
        assertEq(rToken.totalSupply(), 0, "empty");

        rToken.mintPrincipal(address(0xA11CE), 100e18, 1e27);
        assertEq(rToken.totalSupply(), 100e18, "one lender at index 1");

        pool.setIncome(1.5e27);
        assertEq(rToken.totalSupply(), 150e18, "interest accrues to the first lender");

        rToken.mintPrincipal(address(0xB0B), 60e18, 1.5e27);
        assertEq(rToken.totalSupply(), 210e18, "second lender enters at 1.5: 150 + 60");
        assertEq(rToken.totalSupply(), rToken.fairClaims(), "supply = fair claims at 1.5");

        pool.setIncome(3e27);
        assertEq(rToken.fairClaims(), 420e18, "fair claims at 3: 300 + 120");
        assertEq(rToken.totalSupply(), rToken.fairClaims(), "supply = fair claims at 3");

        // The raw principal sum is still available from the base ERC20.
        assertEq(rToken.rawBalance(address(0xA11CE)) + rToken.rawBalance(address(0xB0B)), 160e18, "principals");
    }
}

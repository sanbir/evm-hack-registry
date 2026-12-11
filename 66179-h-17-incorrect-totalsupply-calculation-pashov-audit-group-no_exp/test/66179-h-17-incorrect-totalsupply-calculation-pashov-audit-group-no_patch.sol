// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RToken keeps a normalized
// share supply (each principal divided by its entry index, as the Pashov recommendation
// asks) and totalSupply scales that by the current index instead of the raw principal
// sum. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/66179-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no.sol";

// Patch verification for finding 66179 (Regnum Aurum H-17, RToken.totalSupply).
// The control (the borrower takes the 100e18 gap on the original code) is the PoC's own
// test, test/66179-h-17-incorrect-totalsupply-calculation-pashov-audit-group-no_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66179PatchTest is Test {
    /// Same attack, patched RToken: totalSupply equals the fair claims (300e18), the
    /// borrower's gap is 0, and the run's check that supply was inflated to 400e18 reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        RToken rToken = e.rToken();
        LendingPoolBorrow book = e.book();
        assertEq(asset.balanceOf(address(book)), 300e18, "setup: pool holds the fair claims");

        vm.expectRevert(bytes("supply"));
        e.run();

        // The run was rolled back: the pool keeps all 300e18, the borrower holds nothing.
        assertEq(asset.balanceOf(address(book)), 300e18, "pool intact");
        assertEq(asset.balanceOf(address(e)), 0, "borrower got nothing");
        assertEq(e.taken(), 0, "nothing taken");

        // Build the same state without the exploit's final checks: Alice 100 at index 1,
        // Bob 100 at index 2, income at 2. The reported supply now equals the fair claims,
        // so the borrow path finds no gap and moves nothing.
        rToken.mintPrincipal(address(0xA11CE), 100e18, 1e27);
        rToken.mintPrincipal(address(0xB0B), 100e18, 2e27);
        e.pool().setIncome(2e27);
        assertEq(rToken.totalSupply(), 300e18, "supply = 100*2/1 + 100*2/2");
        assertEq(rToken.fairClaims(), 300e18, "fair claims");
        book.borrowInflated();
        assertEq(asset.balanceOf(address(book)), 300e18, "gap is 0: pool keeps 300e18");
        assertEq(asset.balanceOf(address(this)), 0, "borrower got 0");
        console2.log("patched totalSupply", rToken.totalSupply());
    }

    /// The patched RToken still accrues interest: with one lender, and then with two lenders
    /// at different entry indexes, totalSupply equals the sum of principal * index / userIndex
    /// as the income index grows. (The model's fairClaims() needs both lenders set.)
    function test_patched_totalSupplyTracksFairClaims() public {
        LendingPool pool = new LendingPool();
        RToken rToken = new RToken(pool);
        assertEq(rToken.totalSupply(), 0, "empty");

        rToken.mintPrincipal(address(0xA11CE), 100e18, 1e27);
        assertEq(rToken.totalSupply(), 100e18, "one lender at index 1");
        pool.setIncome(1.5e27);
        assertEq(rToken.totalSupply(), 150e18, "interest accrues: 100 * 1.5");

        rToken.mintPrincipal(address(0xB0B), 300e18, 1.5e27);
        assertEq(rToken.totalSupply(), 450e18, "150 + 300 entered at the current index");
        assertEq(rToken.fairClaims(), 450e18, "fair claims: 100 * 1.5 / 1 + 300 * 1.5 / 1.5");
        pool.setIncome(3e27);
        // Alice: 100 * 3 / 1 = 300. Bob: 300 * 3 / 1.5 = 600.
        assertEq(rToken.totalSupply(), 900e18, "supply at index 3");
        assertEq(rToken.fairClaims(), 900e18, "fair claims at index 3");
    }
}

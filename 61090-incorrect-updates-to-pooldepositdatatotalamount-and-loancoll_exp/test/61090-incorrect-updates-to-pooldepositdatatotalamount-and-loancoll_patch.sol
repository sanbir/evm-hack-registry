// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateWithRepayWithCollateral
// subtracts only principalPaid from depositData.totalAmount, as Folks Finance shipped in
// xchain-contracts PR #196 (commit 8db6321). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/61090-incorrect-updates-to-pooldepositdatatotalamount-and-loancoll.sol";

// Patch verification for finding 61090 (repay-with-collateral double-counts interest into
// pool.depositData.totalAmount). The control (the attack works on the original code) is the
// PoC's own test, test/61090-incorrect-updates-to-pooldepositdatatotalamount-and-loancoll_exp.sol
// (test_exploit).
//
// Run offline: forge test --offline -vv
contract Folks61090PatchTest is Test {
    /// Same attack, patched pool: after the repay-with-collateral totalAmount is 100, equal to the
    /// pool's token balance, so the run's check that it was inflated to 160 reverts and the whole
    /// run is rolled back. Replaying the same steps by hand shows nobody gains or loses anything.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockUSDC token = e.token();
        HubPool pool = e.pool();
        HonestDepositor carol = e.carol();

        vm.expectRevert(bytes("totalDeposited not inflated to 160"));
        e.run();

        // Rolled back: the attacker keeps its 1000, the pool is empty, Carol never deposited.
        assertEq(token.balanceOf(address(e)), 1000, "exploit keeps its capital, no profit");
        assertEq(token.balanceOf(address(pool)), 0, "pool untouched");
        assertEq(pool.totalDeposited(), 0, "no deposits booked");
        assertEq(pool.shares(address(carol)), 0, "carol untouched");

        // The same sequence, step by step, without the run's require()s.
        MockUSDC t = new MockUSDC();
        HubPool p = new HubPool(t);
        HonestDepositor c = new HonestDepositor(t, p);
        t.mint(address(this), 1000);
        t.approve(address(p), 1000);
        p.deposit(1000);
        p.borrowVariable(900);
        p.accrueInterest(address(this), 60);
        p.repayWithCollateral(900, 60, 0);

        // Accounting matches the tokens: 100 booked, 100 held, nothing borrowed.
        assertEq(p.totalDeposited(), 100, "totalAmount = 1000 - 900 principal");
        assertEq(p.totalBorrowed(), 0, "loan cleared");
        assertEq(t.balanceOf(address(p)), 100, "pool holds 100");
        assertEq(p.totalDeposited() - p.totalBorrowed(), t.balanceOf(address(p)), "no accounting gap");

        // Carol deposits 100 at a fair index and gets 40 shares (100 * 40 / 100).
        c.deposit(100);
        assertEq(p.shares(address(c)), 40, "carol shares");
        assertEq(p.sharesToUnderlying(40), 100, "carol's shares are worth her 100");

        // The attacker redeems its 40 leftover shares first: 100, not 160. With the 900 it
        // borrowed it ends where it started (1000): no profit.
        uint256 before = t.balanceOf(address(this));
        p.redeem(p.shares(address(this)));
        assertEq(t.balanceOf(address(this)) - before, 100, "attacker redeems 100");
        assertEq(t.balanceOf(address(this)), 1000, "attacker: 900 borrowed + 100 = start capital");

        // Carol is made whole.
        uint256 carolBefore = t.balanceOf(address(c));
        c.redeemAll();
        assertEq(t.balanceOf(address(c)) - carolBefore, 100, "carol gets her 100 back");
        assertEq(t.balanceOf(address(p)), 0, "pool paid everyone");
        assertEq(p.totalDeposited(), 0, "books empty");
    }

    /// Honest use of the patched pool: a lender and a borrower share the pool; the borrower repays
    /// principal + interest with collateral. The booked deposits stay equal to the tokens the pool
    /// holds, the interest goes to the depositors, and both redeem in full.
    function test_patched_repayWithCollateralPaysInterestToDepositors() public {
        MockUSDC t = new MockUSDC();
        HubPool p = new HubPool(t);
        HonestDepositor lender = new HonestDepositor(t, p);

        lender.deposit(1000);
        t.mint(address(this), 1000);
        t.approve(address(p), 1000);
        p.deposit(1000);
        p.borrowVariable(500);
        p.accrueInterest(address(this), 50);
        assertEq(p.debt(address(this)), 550, "debt with interest");

        p.repayWithCollateral(500, 50, 0);
        assertEq(p.debt(address(this)), 0, "debt cleared");
        assertEq(p.totalBorrowed(), 0, "borrow principal cleared");
        assertEq(p.totalDeposited(), 1500, "2000 - 500 principal");
        assertEq(t.balanceOf(address(p)), 1500, "pool holds 1500");
        assertEq(p.shares(address(this)), 450, "1000 - 550 shares burned for principal + interest");

        // The lender's 1000 shares now carry part of the interest the borrower paid.
        uint256 lenderClaim = p.sharesToUnderlying(p.shares(address(lender)));
        uint256 borrowerClaim = p.sharesToUnderlying(p.shares(address(this)));
        assertGt(lenderClaim, 1000, "lender earns interest");
        assertLe(lenderClaim + borrowerClaim, t.balanceOf(address(p)), "claims covered by tokens");

        // Both redeem in full (the last redeemer also gets the rounding remainder).
        uint256 b0 = t.balanceOf(address(this));
        p.redeem(p.shares(address(this)));
        assertEq(t.balanceOf(address(this)) - b0, borrowerClaim, "borrower redeems its claim");
        uint256 l0 = t.balanceOf(address(lender));
        lender.redeemAll();
        assertGe(t.balanceOf(address(lender)) - l0, lenderClaim, "lender redeems at least its claim");
        console2.log("lender redeemed", t.balanceOf(address(lender)) - l0);
        assertLe(t.balanceOf(address(p)), 1, "only rounding dust left");
        console2.log("lender claim after interest", lenderClaim);
        console2.log("borrower claim", borrowerClaim);
    }
}

// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MathUtils.calcUtilisationRatio
// reverts with RatioExceedsOne when totalDebt > totalDeposits, the guard Folks Finance
// shipped in PR #225 (commit 91ab9a3). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/61019-infinite-interest-rate-bug-immunefi-folks-finance-git.sol";

// Patch verification for finding 61019 (Folks Finance "Infinite Interest rate bug").
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61019-infinite-interest-rate-bug-immunefi-folks-finance-git_exp.sol.
//
// Run offline: cd 61019-infinite-interest-rate-bug-immunefi-folks-finance-git_exp && forge test --offline -vv
contract InfiniteInterestRatePatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant HONEST = 0x000000000000000000000000000000000000600d;

    uint256 internal constant HONEST_DEPOSIT = 50_000;
    uint256 internal constant ATTACKER_DEPOSIT = 50_000;
    uint256 internal constant BORROW_AMOUNT = 1e18;

    /// Same attack, patched pool: the borrow that pushes totalDebt (1e18) above
    /// totalDeposits (1e5) reverts with RatioExceedsOne, so the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(MathUtils.RatioExceedsOne.selector);
        e.run();

        // Nothing happened: no exploded rate, no over-mint, nothing stolen, and the
        // attacker EOA holds no pool token (the token itself was never kept).
        assertEq(e.buggyVarRate(), 0, "no rate recorded");
        assertEq(e.attackerClaim(), 0, "no over-minted claim");
        assertEq(e.stolenToAttacker(), 0, "nothing stolen");
        assertEq(e.underlyingAddr(), address(0), "run rolled back entirely");
    }

    /// The attack's steps one by one against the patched pool: the debt push reverts, the
    /// rate stays at its normal level, and after accrual each depositor gets back exactly
    /// what they put in; the honest co-depositor is not drained.
    function test_patched_honestDepositorKeepsFunds() public {
        MiniToken token = new MiniToken("Folks Pool Token", "TKN");
        HubPool pool = new HubPool(address(token));

        token.mint(address(pool), HONEST_DEPOSIT);
        pool.creditDeposit(HONEST, HONEST_DEPOSIT);
        token.mint(address(pool), ATTACKER_DEPOSIT);
        pool.creditDeposit(address(this), ATTACKER_DEPOSIT);
        uint256 rateBefore = pool.getVariableBorrowInterestRate();

        vm.expectRevert(MathUtils.RatioExceedsOne.selector);
        pool.updateWithBorrow(BORROW_AMOUNT, false);

        uint256 rateAfter = pool.getVariableBorrowInterestRate();
        assertEq(rateAfter, rateBefore, "rate unchanged by the blocked borrow");
        assertLt(rateAfter, 1e18, "rate stays bounded");
        emit log_named_uint("variable borrow rate (1e18 = 100%/yr)", rateAfter);

        pool.accrueIndexes(1);
        uint256 attackerClaim = pool.previewUnderlying(pool.fToken(address(this)));
        assertEq(attackerClaim, ATTACKER_DEPOSIT, "attacker claim = own deposit, no over-mint");

        uint256 got = pool.withdraw(address(this), pool.fToken(address(this)));
        assertEq(got, ATTACKER_DEPOSIT, "attacker gets back only its 50_000");
        assertEq(token.balanceOf(address(pool)), HONEST_DEPOSIT, "honest 50_000 still in the pool");

        uint256 honestF = pool.fToken(HONEST);
        vm.prank(HONEST);
        uint256 honestGot = pool.withdraw(HONEST, honestF);
        assertEq(honestGot, HONEST_DEPOSIT, "honest depositor recovers its 50_000");
        assertEq(token.balanceOf(HONEST), HONEST_DEPOSIT, "honest tokens delivered");
    }

    /// A normal borrow within the deposits still works: utilisation 20%, the rate stays
    /// small, a year of accrual grows the deposit index by a sane amount, and a depositor
    /// can withdraw.
    function test_patched_legitimateBorrowAndAccrualStillWork() public {
        MiniToken token = new MiniToken("Folks Pool Token", "TKN");
        HubPool pool = new HubPool(address(token));

        token.mint(address(pool), 1e18);
        pool.creditDeposit(address(this), 1e18);
        pool.updateWithBorrow(2e17, false); // 20% utilisation, debt <= deposits

        uint256 varRate = pool.getVariableBorrowInterestRate();
        assertGt(varRate, 0.0175e18, "rate rose above the base vr0");
        assertLt(varRate, 0.1e18, "rate below 10%/yr");
        emit log_named_uint("variable borrow rate at 20% utilisation", varRate);

        pool.accrueIndexes(365 days);
        uint256 index = pool.getDepositInterestIndex();
        assertGt(index, 1e18, "deposit index grew");
        assertLt(index, 1.05e18, "deposit index grew by under 5% in a year");
        emit log_named_uint("deposit index after one year", index);

        uint256 got = pool.withdraw(address(this), pool.fToken(address(this)) / 2);
        assertGt(got, 0.5e18, "half the receipt redeems for more than half the principal");
        emit log_named_uint("withdrawn for half the receipt", got);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AuctionHouse.settleWithBuyout
// calls Pool.loanLiquidation() on a lender that is a LoanManager right after paying it,
// the fix Gondi shipped for H-06. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/35208-h-06-function-settlewithbuyout-does-not-call-loanmanagerloan.sol";

// Patch verification for finding 35208 (Gondi H-06, settleWithBuyout skips loanLiquidation).
// The control (the repaid principal is locked on the original code) is the PoC's own test,
// test/35208-h-06-function-settlewithbuyout-does-not-call-loanmanagerloan_exp.sol.
//
// Run offline: forge test --offline -vv
contract SettleBuyoutLoanLiquidationPatchTest is Test {
    uint256 internal constant DEPOSIT = 100e18;
    uint256 internal constant POOL_PRINCIPAL = 50e18;
    uint256 internal constant MAIN_PRINCIPAL = 100e18;

    /// Same run, patched AuctionHouse: the buyout books the Pool's repayment, so the run's
    /// check that outstanding was NOT cleared fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Pool pool = exp.pool();
        MockERC20 usdc = exp.usdc();

        vm.expectRevert(bytes("outstanding not cleared"));
        exp.run();

        // Rolled back: nothing is stuck on the Pool.
        assertEq(usdc.balanceOf(address(pool)), 0, "no tokens on pool");
        assertEq(pool.lockedUnaccounted(), 0, "nothing locked");
        assertEq(usdc.balanceOf(address(exp)), DEPOSIT + POOL_PRINCIPAL + MAIN_PRINCIPAL, "exploit balance intact");

        // The same steps, driven from this test against the patched contracts: the
        // repaid principal is booked as cash and the depositor can withdraw all of it.
        (MockERC20 t, Pool p, AuctionHouse house) = _deploy();
        t.mint(address(this), DEPOSIT + MAIN_PRINCIPAL);
        p.deposit(DEPOSIT, address(this));
        p.bookLoan(POOL_PRINCIPAL);
        address[] memory lenders = new address[](2);
        uint256[] memory principals = new uint256[](2);
        lenders[0] = address(this);
        lenders[1] = address(p);
        principals[0] = MAIN_PRINCIPAL;
        principals[1] = POOL_PRINCIPAL;
        uint256 id = house.openAuction(address(t), lenders, principals);
        house.settleWithBuyout(id);

        assertEq(t.balanceOf(address(p)), DEPOSIT, "pool holds 100e18");
        assertEq(p.outstanding(), 0, "outstanding cleared");
        assertEq(p.cashAccounting(), DEPOSIT, "repaid principal is cash");
        assertEq(p.lockedUnaccounted(), 0, "nothing locked");
        console2.log("patched: outstanding / cashAccounting / locked");
        console2.log(p.outstanding());
        console2.log(p.cashAccounting());
        console2.log(p.lockedUnaccounted());

        uint256 before = t.balanceOf(address(this));
        p.withdraw(DEPOSIT, address(this));
        assertEq(t.balanceOf(address(this)) - before, DEPOSIT, "depositor withdraws the full 100e18");
        assertEq(t.balanceOf(address(p)), 0, "pool empty");
        assertEq(p.shares(address(this)), 0, "shares burned");
    }

    /// An EOA junior lender is still paid by plain transfer (no hook), a Pool lender is
    /// paid and booked, the loan record is liquidated once, and a second settle reverts.
    function test_patched_buyoutPaysEoaAndBooksPoolLender() public {
        (MockERC20 t, Pool p, AuctionHouse house) = _deploy();
        address eoa = address(0xBEEF);
        t.mint(address(this), DEPOSIT + MAIN_PRINCIPAL + 30e18);
        p.deposit(DEPOSIT, address(this));
        p.bookLoan(40e18);

        address[] memory lenders = new address[](3);
        uint256[] memory principals = new uint256[](3);
        lenders[0] = eoa;
        lenders[1] = address(this);
        lenders[2] = address(p);
        principals[0] = 30e18;
        principals[1] = MAIN_PRINCIPAL;
        principals[2] = 40e18;
        uint256 id = house.openAuction(address(t), lenders, principals);

        vm.prank(eoa);
        vm.expectRevert(bytes("not main"));
        house.settleWithBuyout(id);

        uint256 mainBefore = t.balanceOf(address(this));
        house.settleWithBuyout(id);

        assertEq(t.balanceOf(eoa), 30e18, "EOA lender paid");
        assertEq(mainBefore - t.balanceOf(address(this)), 70e18, "main lender paid 30 + 40");
        assertEq(p.outstanding(), 0, "pool loan cleared");
        assertEq(p.cashAccounting(), DEPOSIT, "pool cash 60 + 40");
        assertEq(t.balanceOf(address(p)), DEPOSIT, "pool balance matches cash");
        (,,, bool settled) = house.auctions(id);
        assertTrue(settled, "settled");

        vm.expectRevert(bytes("settled"));
        house.settleWithBuyout(id);
    }

    function _deploy() internal returns (MockERC20 t, Pool p, AuctionHouse house) {
        t = new MockERC20();
        MultiSourceLoanStub stub = new MultiSourceLoanStub();
        p = new Pool(t);
        house = new AuctionHouse(stub);
        t.approve(address(p), type(uint256).max);
        t.approve(address(house), type(uint256).max);
    }
}

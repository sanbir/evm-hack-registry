// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// Patched copy: Router.borrowTokenFromGt reverts with GtNotOwnedBySender unless
// msg.sender is gt.ownerOf(gtId), the check in the published TermMaxRouter.
// The Exploit and the rest of the file are otherwise the vulnerable source.
import "../patch/src/test/54894-an-attacker-can-steal-debt-tokens-by-using-the-user-s-gtid-c.sol";

// Patch verification for finding 54894 (borrowTokenFromGt ignores GT ownership).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/54894-an-attacker-can-steal-debt-tokens-by-using-the-user-s-gtid-c_exp.sol.
//
// Run offline, from this folder: forge test --offline -vv
contract Finding54894PatchTest is Test {
    /// Same attack, patched router: run() reverts at the owner check, so the
    /// attacker's debt balance stays 0 and gtId 1 records no debt.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.debt().balanceOf(address(e)), 0, "setup: attacker debt");
        assertEq(e.gt().debtOf(e.GT_ID()), 0, "setup: gt debt");
        assertEq(e.gt().ownerOf(e.GT_ID()), address(0), "setup: gt not minted yet");

        vm.expectRevert(abi.encodeWithSelector(GtNotOwnedBySender.selector));
        e.run();

        assertEq(e.debt().balanceOf(address(e)), 0, "attacker received nothing");
        assertEq(e.gt().debtOf(e.GT_ID()), 0, "victim gt debt unchanged");
        assertEq(e.gt().ownerOf(e.GT_ID()), address(0), "gt mint rolled back");
        emit log_named_uint("attacker debt", e.debt().balanceOf(address(e)));
        emit log_named_uint("victim gt debt", e.gt().debtOf(e.GT_ID()));
    }

    /// The owner can still borrow against their own GT. A later call from someone
    /// else reverts and leaves that debt in place.
    function test_patched_ownerBorrowStillWorks() public {
        ERC20 debt = new ERC20("Debt", "DEBT", 8);
        ERC20 ft = new ERC20("FT", "FT", 8);
        ERC20 xt = new ERC20("XT", "XT", 8);
        Gt gt = new Gt();
        Market market = new Market(ft, xt, debt, gt);
        Router router = new Router(gt);

        uint256 id = 1;
        uint256 borrowAmt = 80e8;
        gt.mint(address(this), id);
        gt.approve(address(router), id);

        debt.mint(address(this), 100e8);
        debt.approve(address(market), 100e8);
        market.mint(address(this), 100e8);
        assertEq(debt.balanceOf(address(this)), 0, "owner spent debt to mint XT");
        assertEq(xt.balanceOf(address(this)), 100e8, "owner received XT");

        xt.approve(address(router), borrowAmt);
        router.borrowTokenFromGt(address(this), market, id, borrowAmt);

        assertEq(debt.balanceOf(address(this)), borrowAmt, "owner received 80e8 debt");
        assertEq(gt.debtOf(id), borrowAmt, "owner GT records 80e8");
        assertEq(gt.ownerOf(id), address(this), "owner unchanged");
        assertEq(xt.balanceOf(address(this)), 20e8, "80e8 XT spent");
        emit log_named_uint("owner debt tokens", debt.balanceOf(address(this)));
        emit log_named_uint("owner gt debt", gt.debtOf(id));

        address attacker = address(0xBEEF);
        debt.mint(attacker, 100e8);
        vm.startPrank(attacker);
        debt.approve(address(market), 100e8);
        market.mint(attacker, 100e8);
        xt.approve(address(router), borrowAmt);
        vm.expectRevert(abi.encodeWithSelector(GtNotOwnedBySender.selector));
        router.borrowTokenFromGt(attacker, market, id, borrowAmt);
        vm.stopPrank();

        assertEq(gt.debtOf(id), borrowAmt, "gt debt stays 80e8");
        assertEq(debt.balanceOf(address(this)), borrowAmt, "owner keeps 80e8");
        assertEq(debt.balanceOf(attacker), 0, "attacker received nothing");
        assertEq(gt.ownerOf(id), address(this), "still the owner");
        emit log_named_uint("attacker debt tokens", debt.balanceOf(attacker));
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): after the swap,
// LeverageManager._acquireBorrowTokenForRepayment redeems pair.balanceOf(address(this))
// (every lending-pair share the swap minted) and no longer overwrites _podAmtRemaining
// with redeem's return value. That is the change Peapods shipped in the fixes-review
// commit 53ac764. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/45985-c-03-removeleverage-uses-an-incorrect-amount-when-redeeming.sol";

// Patch verification for finding 45985 (C-03, removeLeverage redeems the leftover pod
// amount instead of the lending-pair shares). The control (the bug happens on the
// original code) is the PoC's own test,
// test/45985-c-03-removeleverage-uses-an-incorrect-amount-when-redeeming_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45985PatchTest is Test {
    /// Same run, patched manager: all 990 shares are redeemed, the debt is cleared and the
    /// position owner receives 990 borrow tokens, so the run's check that 980 shares are
    /// stuck fails with "stuck" and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LeverageManager mgr = e.mgr();
        LendingPair pair = e.pair();
        Token borrowToken = e.borrowToken();
        Token pod = e.pod();

        vm.expectRevert(bytes("stuck"));
        e.run();

        // Rolled back: nothing moved.
        assertEq(pair.balanceOf(address(mgr)), 0, "no shares on the manager");
        assertEq(borrowToken.balanceOf(address(pair)), 1000 ether, "pair untouched");
        assertEq(pod.balanceOf(address(e)), 1000 ether, "owner still has its pods");

        // The same deleverage the run performs (1000 pods, 990 to repay), made by the
        // same position owner, now completes: no shares stuck, debt cleared, 990 paid out.
        vm.startPrank(address(e));
        pod.approve(address(mgr), 1000 ether);
        mgr.removeLeverage(1000 ether, 990 ether);
        vm.stopPrank();

        assertEq(pair.balanceOf(address(mgr)), 0, "every minted share redeemed");
        assertEq(pair.totalSupply(), 0, "no shares outstanding");
        assertEq(mgr.debt(), 0, "debt cleared");
        assertEq(borrowToken.balanceOf(address(e)), 990 ether, "owner receives 990");
        assertEq(borrowToken.balanceOf(address(mgr)), 0, "nothing left on the manager");
        assertEq(borrowToken.balanceOf(address(pair)), 10 ether, "pair paid out 990");
        assertEq(pod.balanceOf(address(mgr)), 10 ether, "10 unspent pods");
        console2.log("patched: borrow tokens received by the owner");
        console2.log(borrowToken.balanceOf(address(e)));
    }

    /// The patched deleverage works for other sizes and repeatedly: each call redeems
    /// exactly the shares its swap minted and pays out exactly the repay amount.
    function test_patched_deleverageRedeemsMintedShares() public {
        Token pod = new Token("POD");
        Token borrowToken = new Token("BORROW");
        LendingPair pair = new LendingPair(borrowToken);
        Dex dex = new Dex(pair);
        LeverageManager mgr = new LeverageManager(pod, borrowToken, pair, dex);
        borrowToken.mint(address(pair), 1000 ether);
        pod.mint(address(this), 1000 ether);
        pod.approve(address(mgr), type(uint256).max);

        // 500 pods, 300 to repay: 300 pods swapped, 300 shares minted and redeemed.
        mgr.removeLeverage(500 ether, 300 ether);
        assertEq(mgr.debt(), 0, "first debt cleared");
        assertEq(borrowToken.balanceOf(address(this)), 300 ether, "first payout");
        assertEq(pair.balanceOf(address(mgr)), 0, "first: no shares left");
        assertEq(pod.balanceOf(address(mgr)), 200 ether, "first: 200 unspent pods");

        // A second, smaller deleverage: 100 pods, 40 to repay.
        mgr.removeLeverage(100 ether, 40 ether);
        assertEq(mgr.debt(), 0, "second debt cleared");
        assertEq(borrowToken.balanceOf(address(this)), 340 ether, "second payout");
        assertEq(pair.balanceOf(address(mgr)), 0, "second: no shares left");
        assertEq(pair.totalSupply(), 0, "no shares outstanding");
        assertEq(borrowToken.balanceOf(address(pair)), 660 ether, "pair paid out 340");
        assertEq(pod.balanceOf(address(mgr)), 260 ether, "unspent pods accumulate, as before");
    }
}

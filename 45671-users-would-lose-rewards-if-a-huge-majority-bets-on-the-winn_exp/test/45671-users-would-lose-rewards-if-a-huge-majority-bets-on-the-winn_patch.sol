// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Treasury computes the
// UpDown rate in RATE_PRECISION_AMPLIFIER (1e9) units instead of FEE_DENOMINATOR (1e4)
// units, and distributeWithoutFee divides by the same 1e9, as Xyro's deployed Treasury
// does. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/45671-users-would-lose-rewards-if-a-huge-majority-bets-on-the-winn.sol";

// Patch verification for finding 45671 (UpDown rate rounds to 0 when the winners dominate).
// The control (the bug on the original code) is the PoC's own test,
// test/45671-users-would-lose-rewards-if-a-huge-majority-bets-on-the-winn_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45671PatchTest is Test {
    /// Same run, patched Treasury: the rate is no longer 0, so the PoC's own
    /// `require(lastRate == 0, "rate")` reverts and the run is rolled back. Replaying the
    /// same deposits and finalize shows the winner now receives the losing pot.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Treasury treasury = e.treasury();

        vm.expectRevert(bytes("rate"));
        e.run();

        // The run was rolled back: nothing moved.
        assertEq(token.balanceOf(address(e.winner())), 100_000_000 ether, "winner keeps deposit");
        assertEq(token.balanceOf(address(treasury)), 0, "treasury empty");

        // Same steps as run(): 100 on the losing (up) side, 100,000,000 on the winning
        // (down) side, finalize for the winner.
        e.whale().fund(treasury, token, false, 100);
        e.winner().fund(treasury, token, true, 100_000_000);
        treasury.finalize(address(e.winner()));

        uint256 rate = treasury.lastRate();
        emit log_named_uint("patched rate (1e9 units)", rate);
        emit log_named_decimal_uint("winner paid", treasury.lastPayout(), 18);
        emit log_named_decimal_uint("treasury keeps", token.balanceOf(address(treasury)), 18);

        assertEq(rate, 1_000, "rate = 99 / 99,000,000 in 1e9 units");
        // Deposit minus the 1% fee (99,000,000) plus the net losing pot (99).
        assertEq(treasury.lastPayout(), 99_000_099 ether, "winner gets the losing pot");
        assertEq(token.balanceOf(address(e.winner())), 99_000_099 ether, "winner balance");
        // The treasury keeps only the fees: 1,000,000 from the winners + 1 from the losers.
        assertEq(token.balanceOf(address(treasury)), 1_000_001 ether, "treasury keeps only fees");
        assertEq(token.balanceOf(address(treasury)), treasury.collectedFee(), "no stuck pot");
    }

    /// Ordinary games still pay correctly with the 1e9 rate.
    function test_patched_balancedGamesPayTheLosingPot() public {
        // Equal pots: 1,000 vs 1,000. Winner gets 990 back + 990 of the losing pot.
        (Treasury t1, Token k1, Side w1) = _game(1_000, 1_000);
        assertEq(t1.lastRate(), 1e9, "1:1 rate");
        assertEq(t1.lastPayout(), 1_980 ether, "990 + 990");
        assertEq(k1.balanceOf(address(w1)), 1_980 ether, "winner balance");
        assertEq(k1.balanceOf(address(t1)), 20 ether, "treasury keeps the 1% fees");
        assertEq(t1.collectedFee(), 20 ether, "fees booked");

        // 1,000 losing vs 3,000 winning: rate 1/3, rounding dust only at 1e-9.
        (Treasury t2, Token k2, Side w2) = _game(1_000, 3_000);
        assertEq(t2.lastRate(), 333_333_333, "1/3 rate");
        assertEq(t2.lastPayout(), 3_959_999_999_010_000_000_000, "2,970 + 989.99999901");
        assertEq(k2.balanceOf(address(w2)), t2.lastPayout(), "winner balance");
        assertEq(t2.collectedFee(), 40 ether, "fees booked");
        assertApproxEqAbs(k2.balanceOf(address(t2)), 40 ether, 1e12, "treasury keeps fees + dust");
    }

    function _game(uint256 lost, uint256 won) internal returns (Treasury t, Token k, Side winnerSide) {
        k = new Token();
        t = new Treasury(k);
        Side loserSide = new Side();
        winnerSide = new Side();
        k.mint(address(loserSide), lost * 1e18);
        k.mint(address(winnerSide), won * 1e18);
        loserSide.fund(t, k, false, lost);
        winnerSide.fund(t, k, true, won);
        t.finalize(address(winnerSide));
    }
}

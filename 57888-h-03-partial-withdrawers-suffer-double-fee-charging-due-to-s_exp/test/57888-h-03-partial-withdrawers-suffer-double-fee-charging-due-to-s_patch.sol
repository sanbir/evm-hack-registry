// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FundContract._updateUserWithdrawal
// subtracts the redeemed shares' part of managementFee before it reduces the shares, as
// Shieldify's H-03 recommendation asks. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/57888-h-03-partial-withdrawers-suffer-double-fee-charging-due-to-s.sol";

// Patch verification for finding 57888 (Harmonix fundContract: a partial redeem leaves
// managementFee at the original full fee). The control (the double charge happens on the
// original code) is the PoC's own test,
// test/57888-h-03-partial-withdrawers-suffer-double-fee-charging-due-to-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57888PatchTest is Test {
    address internal constant FEE = 0x0000000000000000000000000000000000000B0b;

    /// Same run, patched fund: after the first half the stored fee is 50, not 100, so the
    /// exploit's check that the fee was left unreduced fails and the run is rolled back.
    /// Replaying the same two half redeems by hand charges 50 + 50 = 100 in total.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        FundContract fund = e.fund();

        vm.expectRevert(bytes("stored fee was reduced"));
        e.run();

        // Rolled back: no fee was taken.
        assertEq(token.balanceOf(FEE), 0, "fee receiver got nothing");
        assertEq(fund.redeemCount(), 0, "no redeem kept");

        // The same position (1000 shares, 1000 assets, fee 100) redeemed in two halves.
        token.mint(address(fund), 1000 ether);
        fund.seed(address(this), 1000, 1000 ether, 100 ether);

        uint256 first = fund.redeem(500);
        (,, uint256 feeLeft) = fund.withdrawals(address(this));
        uint256 second = fund.redeem(500);

        assertEq(first, 50 ether, "first half pays 50");
        assertEq(feeLeft, 50 ether, "stored fee reduced to the 50 still owed");
        assertEq(second, 50 ether, "second half pays 50, not 100");
        assertEq(token.balanceOf(FEE), 100 ether, "fee receiver gets the 100 fee once");
        assertEq(token.balanceOf(address(this)), 900 ether, "user gets 1000 - 100");
        console2.log("patched fees (first, second, total)");
        console2.log(first);
        console2.log(second);
        console2.log(token.balanceOf(FEE));
    }

    /// Partial redeems of any split charge exactly the stored fee in total, and a single
    /// full redeem charges it once, as before the patch.
    function test_patched_partialRedeemsChargeTheFeeOnce() public {
        MockToken token = new MockToken();
        FundContract fund = new FundContract(address(token), FEE);

        // One full redeem: unchanged behaviour, fee 100, user 900.
        address alice = address(0xA11CE);
        token.mint(address(fund), 1000 ether);
        fund.seed(alice, 1000, 1000 ether, 100 ether);
        vm.prank(alice);
        assertEq(fund.redeem(1000), 100 ether, "full redeem fee");
        assertEq(token.balanceOf(alice), 900 ether, "full redeem payout");
        (uint256 a, uint256 s, uint256 f) = fund.withdrawals(alice);
        assertEq(a + s + f, 0, "withdrawal fully closed");

        // Uneven thirds-ish split: 300 + 300 + 400 shares of a 1000-share, 100-fee position.
        address bob = address(0xB0B5);
        token.mint(address(fund), 1000 ether);
        fund.seed(bob, 1000, 1000 ether, 100 ether);
        vm.startPrank(bob);
        uint256 f1 = fund.redeem(300);
        uint256 f2 = fund.redeem(300);
        uint256 f3 = fund.redeem(400);
        vm.stopPrank();
        assertEq(f1, 30 ether, "300 shares pay 30");
        assertEq(f2, 30 ether, "next 300 pay 30");
        assertEq(f3, 40 ether, "last 400 pay 40");
        assertEq(f1 + f2 + f3, 100 ether, "total equals the stored fee");
        assertEq(token.balanceOf(bob), 900 ether, "bob gets 1000 - 100");

        // Rounding: 3 shares, 100 wei fee. Integer division per partial, but the remainder
        // is kept in storage and the last redeem takes exactly what is left.
        address carol = address(0xCA201);
        token.mint(address(fund), 999);
        fund.seed(carol, 3, 999, 100);
        vm.startPrank(carol);
        uint256 r1 = fund.redeem(1);
        uint256 r2 = fund.redeem(1);
        uint256 r3 = fund.redeem(1);
        vm.stopPrank();
        assertEq(r1 + r2 + r3, 100, "fee charged exactly once despite rounding");
        assertEq(token.balanceOf(FEE), 200 ether + 100, "receiver: 100 + 100 ether + 100 wei");
    }
}

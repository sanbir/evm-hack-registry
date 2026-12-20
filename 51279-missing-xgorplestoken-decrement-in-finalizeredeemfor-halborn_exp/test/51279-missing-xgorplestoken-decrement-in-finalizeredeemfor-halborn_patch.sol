// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): finalizeRedeemFor
// decrements xBorpaBalances when a redeem is finalized, the missing line Halborn
// recommended and the remediation plan records as added. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/51279-missing-xgorplestoken-decrement-in-finalizeredeemfor-halborn.sol";

// Patch verification for finding 51279 (missing xBorpaBalances decrement in finalizeRedeemFor).
// The control (the same Exploit extracts 2000 Gorples after converting 1000 on the original
// code) is the PoC's own test, test/51279-missing-xgorplestoken-decrement-in-finalizeredeemfor-halborn_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding51279PatchTest is Test {
    /// Same attack, patched XGorplesToken: the first SYSTEM finalize zeros the
    /// internal balance, so run() reverts on its inflated-balance check and the
    /// user cannot extract a second 1000 Gorples.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 userStart = e.gorples().balanceOf(address(e.user()));
        uint256 vaultStart = e.gorples().balanceOf(address(e.xToken()));

        vm.expectRevert(bytes("balance should still be inflated"));
        e.run();

        // run() rolled back: convert and the first payout never stuck, and the
        // user still holds only the constructor mint of 1000, not 2000.
        assertEq(e.gorples().balanceOf(address(e.user())), userStart, "user gorples unchanged");
        assertEq(e.gorples().balanceOf(address(e.xToken())), vaultStart, "vault inventory unchanged");
        assertEq(e.xToken().xBorpaBalances(address(e.user())), 0, "no leftover x balance");
        assertEq(userStart, e.AMOUNT(), "constructor minted 1000 to the user");

        // Replay the first half of the attack against a fresh patched vault:
        // SYSTEM finalize pays once and zeros xBorpaBalances, so a second redeem reverts.
        MockGorples g = e.gorples();
        UserWallet user = e.user();
        XGorplesToken x = e.xToken();
        user.approveAndConvert(x, g, e.AMOUNT());
        user.doRedeem(x, e.AMOUNT());
        vm.prank(address(e)); // SYSTEM role is the Exploit, as in run()
        x.finalizeRedeemFor(address(user));

        assertEq(g.balanceOf(address(user)), e.AMOUNT(), "one payout of 1000");
        assertEq(x.xBorpaBalances(address(user)), 0, "balance decremented");
        assertEq(x.getUserRedeemsLength(address(user)), 0, "queue cleared");
        assertEq(g.balanceOf(address(x)), e.AMOUNT(), "vault keeps the unused extra 1000");

        uint256 amount = e.AMOUNT();
        vm.expectRevert(bytes("insufficient x balance"));
        user.doRedeemAgain(x, amount);
        assertEq(g.balanceOf(address(user)), amount, "no second payout");

        console2.log("patched user gorples after one finalize");
        console2.log(g.balanceOf(address(user)));
        console2.log("patched xBorpaBalances after one finalize");
        console2.log(x.xBorpaBalances(address(user)));
        console2.log("patched vault gorples after one finalize");
        console2.log(g.balanceOf(address(x)));
    }

    /// Honest SYSTEM finalize still pays the matured redeem and zeros the
    /// internal balance; the user-facing finalizeRedeem path still works too.
    function test_patched_finalizeRedeemForPaysOnceAndZerosBalance() public {
        MockGorples g = new MockGorples();
        address system = makeAddr("system");
        XGorplesToken x = new XGorplesToken(g, system);
        address u = makeAddr("user");

        g.mint(u, 1000 ether);
        vm.startPrank(u);
        g.approve(address(x), 1000 ether);
        x.convert(1000 ether);
        x.redeem(1000 ether);
        vm.stopPrank();

        vm.prank(system);
        x.finalizeRedeemFor(u);

        assertEq(x.xBorpaBalances(u), 0, "SYSTEM path zeros balance");
        assertEq(g.balanceOf(u), 1000 ether, "user received the payout");
        assertEq(x.getUserRedeemsLength(u), 0, "queue cleared");
        assertEq(g.balanceOf(address(x)), 0, "vault paid out the converted 1000");

        vm.prank(u);
        vm.expectRevert(bytes("insufficient x balance"));
        x.redeem(1000 ether);

        // The original user-facing path still decrements and pays.
        address u2 = makeAddr("user2");
        g.mint(u2, 1000 ether);
        vm.startPrank(u2);
        g.approve(address(x), 1000 ether);
        x.convert(1000 ether);
        x.redeem(1000 ether);
        x.finalizeRedeem(0);
        vm.stopPrank();

        assertEq(x.xBorpaBalances(u2), 0, "finalizeRedeem still zeros balance");
        assertEq(g.balanceOf(u2), 1000 ether, "finalizeRedeem still pays");
    }
}

// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched LOB.receiveTokens: revert unless the token balance rose by `amount`.
// MixBytes' Hanji/XPress fix (_safeTransferFromWithBalanceCheck). LOBFixed is
// unchanged. The control is the original test.
import "../patch/src/test/56840-incorrect-handling-of-fee-on-transfer-tokens-mixbytes-none-x.sol";

contract Finding56840PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same Exploit.run() against the patched book. The victim's 5000 pull
    /// delivers 4500, receiveTokens reverts, and the attacker never receives
    /// the 1000 FEE the original run sent to ATTACKER.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("fee-on-transfer"));
        e.run();

        assertEq(address(e.token()), address(0), "run rolled back the token deploy");
        assertEq(address(e.lob()), address(0), "run rolled back the book deploy");
        assertEq(e.excess(), 0, "no excess recorded");
        assertEq(e.victimShort(), 0, "no victim shortfall recorded");
        assertEq(e.attackerCredit(), 0, "no attacker credit recorded");

        // Replay the same first deposit against a fresh patched book so the
        // victim's tokens and the book's balance can be asserted after the revert.
        Mini token = new Mini();
        LOB lob = new LOB(token);
        Trader victim = new Trader();
        token.setLob(address(lob));
        token.mint(address(victim), 5_000 ether);
        token.mint(address(this), 10_000 ether);

        vm.expectRevert(bytes("fee-on-transfer"));
        victim.deposit(token, lob, 5_000 ether);

        assertEq(token.balanceOf(address(victim)), 5_000 ether, "victim still holds 5000");
        assertEq(token.balanceOf(address(lob)), 0, "book received nothing");
        assertEq(lob.balances(address(victim)), 0, "victim not credited");
        assertEq(token.balanceOf(ATTACKER), 0, "attacker still holds 0");
        console2.log("patched victim", token.balanceOf(address(victim)));
        console2.log("patched book", token.balanceOf(address(lob)));
        console2.log("patched attacker", token.balanceOf(ATTACKER));
    }

    /// A pull whose balance increase equals `amount` is credited and can be
    /// withdrawn. This token takes its fee only when `to` is the address stored
    /// in `lob`; leaving that unset makes a 10000 deposit deliver 10000.
    function test_patched_fullDeliveryCreditsAndWithdraws() public {
        Mini token = new Mini();
        LOB lob = new LOB(token);
        Trader trader = new Trader();
        token.mint(address(trader), 10_000 ether);

        trader.deposit(token, lob, 10_000 ether);

        assertEq(lob.balances(address(trader)), 10_000 ether, "credited the delivered 10000");
        assertEq(token.balanceOf(address(lob)), 10_000 ether, "book holds 10000");
        assertEq(token.balanceOf(address(trader)), 0, "trader deposited 10000");

        vm.prank(address(trader));
        lob.withdraw(10_000 ether);

        assertEq(token.balanceOf(address(trader)), 10_000 ether, "trader withdrawn");
        assertEq(lob.balances(address(trader)), 0, "credit cleared");
        assertEq(token.balanceOf(address(lob)), 0, "book empty");
        console2.log("full delivery withdrawn", token.balanceOf(address(trader)));
    }
}

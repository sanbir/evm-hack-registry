// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VulnPool._getPoolBalance
// returns the internal pool balance `accounted` instead of token.balanceOf(pool), and
// redeem subtracts the payout from it, as Stargate V2's poolBalanceSD does. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/47356-inflation-of-pool-balances-ottersec-none-stargate-v2-pdf.sol";

// Patch verification for finding 47356 (Stargate V2 pool balance inflation).
// The control (the direct transfer is paid out on the original code) is the PoC's own
// test, test/47356-inflation-of-pool-balances-ottersec-none-stargate-v2-pdf_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding47356PatchTest is Test {
    uint256 internal constant AMOUNT = 1000 ether;
    uint256 internal constant GIFT = 1000 ether;

    /// Same run, patched pool: the gift does not move the pool balance, so the exploit's
    /// check that the balance is inflated fails and the run is rolled back. Replaying the
    /// same deposit + gift + redeem by hand pays exactly the 1000 deposit.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        VulnPool vuln = e.vuln();
        DirectSender sender = e.sender();

        vm.expectRevert(bytes("balance not inflated"));
        e.run();

        // Rolled back: the LP still holds its 2000, the pool holds nothing, nothing was paid.
        assertEq(token.balanceOf(address(e)), AMOUNT * 2, "lp kept its tokens");
        assertEq(token.balanceOf(address(vuln)), 0, "pool untouched");
        assertEq(e.vulnPaid(), 0, "nothing paid");

        // The same sequence by hand: deposit 1000, gift 1000, redeem 1000 LP.
        token.mint(address(this), AMOUNT);
        token.approve(address(vuln), AMOUNT);
        vuln.deposit(AMOUNT, address(this));
        sender.send(address(token), address(vuln), GIFT);
        assertEq(token.balanceOf(address(vuln)), AMOUNT + GIFT, "raw balance includes the gift");
        assertEq(vuln.poolBalance(), AMOUNT, "pool balance ignores the gift");

        uint256 paid = vuln.redeem(AMOUNT, address(this));
        assertEq(paid, AMOUNT, "redeem pays the deposit, not the gift");
        assertEq(token.balanceOf(address(this)), AMOUNT, "redeemer got 1000");
        assertEq(token.balanceOf(address(vuln)), GIFT, "the gift stays in the pool");
        assertEq(vuln.poolBalance(), 0, "internal balance back to 0");
        console2.log("patched redeem paid", paid);
    }

    /// The patched pool still serves several LPs: deposits mint 1:1, partial redeems pay
    /// pro rata, and the internal balance tracks every deposit and payout.
    function test_patched_depositAndRedeemTrackPoolBalance() public {
        MockToken token = new MockToken();
        VulnPool pool = new VulnPool(address(token));
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        token.mint(alice, 600 ether);
        token.mint(bob, 400 ether);

        vm.startPrank(alice);
        token.approve(address(pool), 600 ether);
        assertEq(pool.deposit(600 ether, alice), 600 ether, "alice shares");
        vm.stopPrank();
        vm.startPrank(bob);
        token.approve(address(pool), 400 ether);
        assertEq(pool.deposit(400 ether, bob), 400 ether, "bob shares");
        vm.stopPrank();
        assertEq(pool.poolBalance(), 1000 ether, "balance after deposits");
        assertEq(pool.totalSupply(), 1000 ether, "supply after deposits");

        vm.prank(alice);
        assertEq(pool.redeem(250 ether, alice), 250 ether, "alice partial redeem");
        assertEq(pool.poolBalance(), 750 ether, "balance after partial redeem");

        vm.prank(bob);
        assertEq(pool.redeem(400 ether, bob), 400 ether, "bob full redeem");
        vm.prank(alice);
        assertEq(pool.redeem(350 ether, alice), 350 ether, "alice rest");

        assertEq(pool.poolBalance(), 0, "empty pool");
        assertEq(pool.totalSupply(), 0, "no shares left");
        assertEq(token.balanceOf(alice), 600 ether, "alice made whole");
        assertEq(token.balanceOf(bob), 400 ether, "bob made whole");
    }
}

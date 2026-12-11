// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.transferPosition moves
// the sender's whole ethLocked with the tickets and credits it to the recipient, the
// "transfer the entire trader profile" fix Abacus shipped after the OtterSec audit.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run().
import {Exploit, ERC20, Vault, Buyer} from
    "../patch/src/test/48700-vaults-transferfrom-is-not-transferring-locked-ether-otterse.sol";

// Patch verification for finding 48700 (Vault.transferFrom does not move ethLocked).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48700-vaults-transferfrom-is-not-transferring-locked-ether-otterse_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48700PatchTest is Test {
    /// Same run, patched Vault: the buyer now holds the 1 WETH lock, so the run's own
    /// check that the buyer's ethLocked stayed 0 reverts and everything is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 token = e.token();
        Vault vault = e.vault();
        Buyer buyer = e.buyer();

        vm.expectRevert(bytes("buyer ethLocked"));
        e.run();

        // Nothing happened: the seller has only its 1 WETH of capital, the buyer keeps its 1 WETH.
        assertEq(token.balanceOf(address(e)), 1 ether, "seller did not gain");
        assertEq(token.balanceOf(address(buyer)), 1 ether, "buyer kept its WETH");
        assertEq(token.balanceOf(address(vault)), 0, "vault untouched");
        (uint256 t, uint256 l) = vault.trader(address(e));
        assertEq(t + l, 0, "no position booked");
    }

    /// The same steps without the PoC's buggy-value checks: the lock follows the tickets,
    /// the seller's withdraw pays 0, the collateral stays in the vault for the buyer,
    /// and the buyer's adjust works.
    function test_patched_lockedEthFollowsTheTickets() public {
        ERC20 token = new ERC20();
        Vault vault = new Vault(token, false); // the formerly vulnerable mode
        Buyer buyer = new Buyer(token, vault);
        token.mint(address(this), 1 ether);
        token.mint(address(buyer), 1 ether);

        token.approve(address(vault), 1 ether);
        vault.purchase(1 ether);
        buyer.paySeller();
        vault.transferPosition(address(this), address(buyer));

        (uint256 sellerTickets, uint256 sellerLocked) = vault.trader(address(this));
        (uint256 buyerTickets, uint256 buyerLocked) = vault.trader(address(buyer));
        assertEq(sellerTickets, 0, "seller tickets");
        assertEq(sellerLocked, 0, "seller lock released");
        assertEq(buyerTickets, 100, "buyer tickets");
        assertEq(buyerLocked, 1 ether, "buyer received the lock");

        vault.withdraw();
        assertEq(token.balanceOf(address(this)), 1 ether, "seller keeps only the price");
        assertEq(token.balanceOf(address(vault)), 1 ether, "collateral stays in the vault");

        buyer.tryAdjust();
        assertFalse(buyer.adjustReverted(), "buyer can adjust");
        (, buyerLocked) = vault.trader(address(buyer));
        assertEq(buyerLocked, 1 ether - 1, "adjust charged the buyer's lock");
    }

    /// Purchase and withdraw for a holder who never transfers are unchanged.
    function test_patched_purchaseAndWithdrawStillWork() public {
        ERC20 token = new ERC20();
        Vault vault = new Vault(token, false);
        token.mint(address(this), 1 ether);
        token.approve(address(vault), 1 ether);
        vault.purchase(1 ether);
        (uint256 tickets, uint256 locked) = vault.trader(address(this));
        assertEq(tickets, 100, "tickets");
        assertEq(locked, 1 ether, "locked");
        vault.withdraw();
        assertEq(token.balanceOf(address(this)), 1 ether, "collateral returned");
        assertEq(token.balanceOf(address(vault)), 0, "vault empty");
    }
}

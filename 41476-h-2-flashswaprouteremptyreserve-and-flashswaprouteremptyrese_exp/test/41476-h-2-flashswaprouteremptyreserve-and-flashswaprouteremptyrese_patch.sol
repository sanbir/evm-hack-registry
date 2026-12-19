// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): emptyReservePartial
// returns the DS amount it transferred. Everything else is the vulnerable file,
// including emptyReservePartialFixed, the Vault, and Exploit.run().
import "../patch/src/test/41476-h-2-flashswaprouteremptyreserve-and-flashswaprouteremptyrese.sol";

// Patch verification for finding 41476 (Cork emptyReservePartial returns the leftover).
// The control (the last redeem reverts and locks 10 RA on the original code) is the
// PoC's own test, test/41476-h-2-flashswaprouteremptyreserve-and-flashswaprouteremptyrese_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41476PatchTest is Test {
    /// Same run, patched router: the redeem pays the 10 RA back, so run() fails the
    /// check that the redeem reverted and the deposit is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("revert"));
        e.run();

        assertEq(e.ra().balanceOf(address(e.vault())), 0, "vault");
        assertEq(e.ra().balanceOf(address(e)), 10 ether, "holder");
        assertEq(e.router().getLvReserve(), 10 ether, "reserve");
        assertFalse(e.redeemReverted(), "flag");
        console2.log("vault RA after reverted run");
        console2.log(e.ra().balanceOf(address(e.vault())));
        console2.log("holder RA after reverted run");
        console2.log(e.ra().balanceOf(address(e)));
    }

    /// An honest last redeem through the patched emptyReservePartial returns the
    /// deposit, and a partial empty reports the amount taken rather than the leftover.
    function test_patched_lastRedeemPaysRa() public {
        Exploit e = new Exploit();
        uint256 emptied = e.router().emptyReservePartial(4 ether, address(e));
        assertEq(emptied, 4 ether, "partial return");
        assertEq(e.router().lastReturned(), 4 ether, "partial stored");
        assertEq(e.router().getLvReserve(), 6 ether, "partial left");
        assertEq(e.ds().balanceOf(address(e)), 4 ether, "partial moved");

        // Fresh pair for the last-redeem case the report describes.
        Exploit h = new Exploit();
        vm.startPrank(address(h));
        h.ra().approve(address(h.vault()), 10 ether);
        h.vault().deposit(10 ether);
        assertEq(h.ra().balanceOf(address(h.vault())), 10 ether, "deposited");
        h.vault().redeemEarly();
        vm.stopPrank();

        assertEq(h.ra().balanceOf(address(h)), 10 ether, "paid");
        assertEq(h.ra().balanceOf(address(h.vault())), 0, "vault empty");
        assertEq(h.router().lastReturned(), 10 ether, "emptied");
        assertEq(h.router().getLvReserve(), 0, "reserve emptied");
        assertEq(h.ct().balanceOf(address(h.vault())), 0, "ct burned");
        console2.log("partial empty returned");
        console2.log(emptied);
        console2.log("last redeem lastReturned");
        console2.log(h.router().lastReturned());
        console2.log("holder RA after redeem");
        console2.log(h.ra().balanceOf(address(h)));
    }
}

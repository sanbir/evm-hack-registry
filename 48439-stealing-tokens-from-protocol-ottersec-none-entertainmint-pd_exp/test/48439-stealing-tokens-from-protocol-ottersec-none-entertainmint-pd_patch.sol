// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Raises.updateCurrency()
// requires block.timestamp < presaleStart instead of "the raise is Scheduled", the fix
// OtterSec recommended and Entertainmint reported shipping. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, Raises, Token} from "../patch/src/test/48439-stealing-tokens-from-protocol-ottersec-none-entertainmint-pd.sol";

// Patch verification for finding 48439 (raise currency editable after presale minting).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48439-stealing-tokens-from-protocol-ottersec-none-entertainmint-pd_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding48439PatchTest is Test {
    // Raises storage: dust 0, weth 1, attackerRaise 2..9 (owner, currency, balance, minted,
    // presaleStart, presaleEnd, publicStart, funded), otherWeth 10.
    uint256 constant PRESALE_START_SLOT = 6;
    uint256 constant PRESALE_END_SLOT = 7;
    uint256 constant PUBLIC_START_SLOT = 8;

    /// Same attack, patched Raises: the currency switch in the scheduled gap reverts,
    /// so the other project's 10 WETH stays in the contract.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Raises book = e.book();
        Token weth = e.weth();
        assertTrue(book.scheduled(), "setup: raise is in the scheduled gap");
        assertEq(weth.balanceOf(address(book)), 10 ether, "setup: other project's 10 WETH");

        vm.expectRevert(bytes("presale started"));
        e.run();

        (, address currency,,,,,, bool funded) = book.attackerRaise();
        assertEq(currency, address(e.dust()), "currency still the presale token");
        assertFalse(funded, "raise not closed");
        assertEq(weth.balanceOf(address(book)), 10 ether, "other project's WETH stays");
        assertEq(weth.balanceOf(address(e)), 0, "creator got no WETH");
        assertEq(e.taken(), 0, "nothing withdrawn");
        assertEq(book.otherWeth(), 10 ether, "other project still credited");
        console2.log("book WETH after blocked attack", weth.balanceOf(address(book)));
        console2.log("creator WETH", weth.balanceOf(address(e)));
    }

    /// The owner can still change the currency before presale starts; from presaleStart on
    /// (presale and the gap after it) the update reverts, and only the owner may call it.
    function test_patched_updateBeforePresaleStillWorks() public {
        vm.warp(1_000_000);
        Raises book = new Raises();
        book.seedFilledPresale(address(this));
        uint256 start = block.timestamp + 1 days;
        vm.store(address(book), bytes32(PRESALE_START_SLOT), bytes32(start));
        vm.store(address(book), bytes32(PRESALE_END_SLOT), bytes32(start + 1 days));
        vm.store(address(book), bytes32(PUBLIC_START_SLOT), bytes32(start + 2 days));
        assertTrue(book.scheduled(), "scheduled before presale");

        address weth = address(book.weth());
        address dust = address(book.dust());

        // Before presale: the owner switches the currency.
        book.updateCurrency(weth);
        (, address currency,,,,,,) = book.attackerRaise();
        assertEq(currency, weth, "currency updated before presale");

        // A non-owner still cannot.
        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("owner"));
        book.updateCurrency(dust);

        // In the gap after presale (scheduled again) the update is refused.
        vm.warp(start + 1 days + 1);
        assertTrue(book.scheduled(), "scheduled gap after presale");
        vm.expectRevert(bytes("presale started"));
        book.updateCurrency(dust);
        (, currency,,,,,,) = book.attackerRaise();
        assertEq(currency, weth, "currency frozen after presale start");
    }
}

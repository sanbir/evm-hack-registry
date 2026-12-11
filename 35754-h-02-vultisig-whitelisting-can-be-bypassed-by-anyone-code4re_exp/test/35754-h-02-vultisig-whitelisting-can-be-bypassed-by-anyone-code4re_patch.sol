// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Whitelist.checkWhitelist()
// also reverts when the buyer's whitelist index is zero (never whitelisted), the
// condition Vultisig shipped after the Code4rena audit. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re.sol";

// Patch verification for finding 35754 (Vultisig H-02: whitelisting can be bypassed by anyone).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/35754-h-02-vultisig-whitelisting-can-be-bypassed-by-anyone-code4re_exp.sol.
//
// Run offline: forge test --offline -vv
contract Vultisig35754PatchTest is Test {
    // Whitelist storage: slot 0 = _allowedWhitelistIndex, slot 1 = _whitelistIndex mapping.
    uint256 constant WHITELIST_INDEX_SLOT = 1;

    function _setWhitelistIndex(Whitelist wl, address account, uint256 index) internal {
        vm.store(address(wl), keccak256(abi.encode(account, WHITELIST_INDEX_SLOT)), bytes32(index));
    }

    /// Same attack, patched Whitelist: the unlisted buyer (index 0) is rejected with
    /// NotWhitelisted, so no VULT is sold or minted.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        VULT vult = exploit.vult();
        Sale sale = exploit.sale();

        vm.expectRevert(Whitelist.NotWhitelisted.selector);
        exploit.run();

        assertEq(vult.balanceOf(address(exploit)), 0, "no VULT minted to the unlisted buyer");
        assertEq(sale.purchased(address(exploit)), 0, "no purchase recorded");
        assertEq(exploit.purchased(), 0, "exploit recorded nothing");
    }

    /// The whitelist still works: a buyer with an index inside the allowed range buys,
    /// while unlisted, out-of-range and not-yet-opened cases are rejected.
    function test_patched_whitelistedBuyerCanBuy() public {
        VULT vult = new VULT();
        Whitelist wl = new Whitelist();
        Sale sale = new Sale(vult, wl);
        address listed = makeAddr("listed");
        address late = makeAddr("late");
        address unlisted = makeAddr("unlisted");
        _setWhitelistIndex(wl, listed, 3);
        _setWhitelistIndex(wl, late, 11);

        // Sale not opened yet (allowed index 0): even a listed buyer is rejected.
        vm.prank(listed);
        vm.expectRevert(Whitelist.NotWhitelisted.selector);
        sale.buy(100);

        wl.setAllowedWhitelistIndex(10);

        // Listed buyer with index 3 <= 10 buys normally.
        vm.prank(listed);
        sale.buy(100);
        assertEq(vult.balanceOf(listed), 100, "listed buyer receives VULT");
        assertEq(sale.purchased(listed), 100, "purchase recorded");

        // Index 11 is beyond the allowed maximum.
        vm.prank(late);
        vm.expectRevert(Whitelist.NotWhitelisted.selector);
        sale.buy(100);

        // Never whitelisted (index 0): rejected, which is the fix.
        vm.prank(unlisted);
        vm.expectRevert(Whitelist.NotWhitelisted.selector);
        sale.buy(100);
        assertEq(vult.balanceOf(unlisted), 0, "unlisted buyer gets nothing");

        // Raising the maximum admits the later index.
        wl.setAllowedWhitelistIndex(11);
        vm.prank(late);
        sale.buy(50);
        assertEq(vult.balanceOf(late), 50, "later index buys once admitted");
    }
}

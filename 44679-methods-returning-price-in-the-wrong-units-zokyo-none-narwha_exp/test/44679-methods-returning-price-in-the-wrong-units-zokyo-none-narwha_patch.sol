// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TradingVaultV2.getPricePerFullShare
// scales the 6-decimal USDT balance by 10**(18 - USDT_DECIMALS) in the non-zero-supply branch,
// so both branches return the 1e18 unit. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/44679-methods-returning-price-in-the-wrong-units-zokyo-none-narwha.sol";

// Patch verification for finding 44679 (getPricePerFullShare returns 6-decimal units once
// supply is non-zero). The control (borrow pays 1e6 instead of 1e18 on the original code) is
// the PoC's own test, test/44679-methods-returning-price-in-the-wrong-units-zokyo-none-narwha_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44679PatchTest is Test {
    /// Same run, patched vault: the price of one share backed by 1 USDT is 1e18, not 1e6.
    /// The exploit's check that it got the 6-decimal price fails, and nothing is underpaid.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockCredit credit = e.credit();
        TradingVaultV2 vault = e.vault();

        vm.expectRevert(bytes("price"));
        e.run();

        // The run was rolled back: no borrow at a wrong price happened.
        assertEq(credit.balanceOf(address(e)), 0, "borrower got nothing");
        assertEq(credit.balanceOf(address(vault)), 0, "vault untouched");
        assertEq(vault.totalSupply(), 0, "seed rolled back");

        // The same state the exploit builds: 1e18 shares backed by 1e6 raw USDT.
        vault.seed(1e18, 1e6);
        uint256 price = vault.getPricePerFullShare();
        assertEq(price, 1e18, "1 USDT per share in the 1e18 unit");

        // The same borrow against one share now pays the full 1e18 credit.
        credit.mint(address(vault), 1e18);
        vm.prank(address(e));
        vault.borrow(1e18);
        assertEq(credit.balanceOf(address(e)), 1e18, "borrower paid 1e18");
        assertEq(credit.balanceOf(address(vault)), 0, "no shortfall left in the vault");
        console2.log("patched price");
        console2.log(price);
    }

    /// Both branches return the same unit, and the live branch tracks the USDT backing.
    function test_patched_priceUnitConsistentAcrossBranches() public {
        MockCredit credit = new MockCredit();
        TradingVaultV2 vault = new TradingVaultV2(address(credit));

        uint256 empty = vault.getPricePerFullShare();
        assertEq(empty, 1e18, "zero supply: 1e18");

        vault.seed(1e18, 1e6);
        assertEq(vault.getPricePerFullShare(), empty, "1 USDT per share = zero-supply price");

        vault.seed(2e18, 3e6);
        assertEq(vault.getPricePerFullShare(), 1.5e18, "3 USDT over 2 shares = 1.5e18");

        vault.seed(4e18, 1e6);
        assertEq(vault.getPricePerFullShare(), 0.25e18, "1 USDT over 4 shares = 0.25e18");
    }

    /// An honest borrow against part of a share pays credit at the backing value.
    function test_patched_borrowPaysBackingValue() public {
        MockCredit credit = new MockCredit();
        TradingVaultV2 vault = new TradingVaultV2(address(credit));
        vault.seed(2e18, 3e6); // 1.5 USDT per share
        credit.mint(address(vault), 10e18);

        vault.borrow(0.5e18);
        assertEq(credit.balanceOf(address(this)), 0.75e18, "half a share at 1.5 = 0.75 credit");
        assertEq(credit.balanceOf(address(vault)), 10e18 - 0.75e18, "vault keeps the rest");
    }
}

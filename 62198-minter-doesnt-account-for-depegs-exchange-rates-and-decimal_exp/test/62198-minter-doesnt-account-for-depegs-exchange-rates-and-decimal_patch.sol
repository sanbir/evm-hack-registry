// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Minter.mint requires the base
// asset and the minted token to use the same decimals, the check Syntetika added in
// commit a70110c. Everything else is the vulnerable file, including the Exploit.
import {
    Exploit,
    IERC20,
    IMintableERC20,
    Minter,
    Token
} from "../patch/src/test/62198-minter-doesnt-account-for-depegs-exchange-rates-and-decimal.sol";

// Patch verification for finding 62198 (Minter mints the raw base amount as hBTC).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62198-minter-doesnt-account-for-depegs-exchange-rates-and-decimal_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62198PatchTest is Test {
    /// Same attack, patched Minter: the 6-decimal USDC / 8-decimal hBTC pair is rejected,
    /// so no hBTC is minted and no USDC leaves the caller.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token base = e.base();
        Token hil = e.hil();
        Minter minter = e.minter();
        assertEq(base.decimals(), 6, "setup: USDC decimals");
        assertEq(hil.decimals(), 8, "setup: hBTC decimals");

        vm.expectRevert(bytes("decimals mismatch"));
        e.run();

        assertEq(hil.balanceOf(address(e)), 0, "no hBTC credited");
        assertEq(hil.totalSupply(), 0, "no hBTC minted");
        assertEq(base.balanceOf(address(minter)), 0, "no USDC taken");
        assertEq(minter.totalDeposits(), 0, "no deposit booked");
    }

    /// A whitelisted user on a same-decimals pair (8-decimal wrapped BTC -> 8-decimal hBTC)
    /// still mints 1:1, and the minter keeps the deposit.
    function test_patched_sameDecimalsMintStillWorks() public {
        Token wbtc = new Token("Wrapped BTC", "WBTC", 8);
        Token hil = new Token("Hil BTC", "hBTC", 8);
        Minter minter = new Minter(IERC20(address(wbtc)), IMintableERC20(address(hil)));
        minter.setWhitelisted(address(this), true);

        wbtc.mint(address(this), 1e8);
        wbtc.approve(address(minter), 1e8);
        minter.mint(address(this), 1e8);

        assertEq(hil.balanceOf(address(this)), 1e8, "1 hBTC for 1 WBTC");
        assertEq(wbtc.balanceOf(address(minter)), 1e8, "minter holds the WBTC");
        assertEq(wbtc.balanceOf(address(this)), 0, "caller paid the WBTC");
        assertEq(minter.totalDeposits(), 1e8, "deposit booked");
    }

    /// The whitelist still applies on the patched path.
    function test_patched_whitelistStillEnforced() public {
        Token wbtc = new Token("Wrapped BTC", "WBTC", 8);
        Token hil = new Token("Hil BTC", "hBTC", 8);
        Minter minter = new Minter(IERC20(address(wbtc)), IMintableERC20(address(hil)));
        wbtc.mint(address(this), 1e8);
        wbtc.approve(address(minter), 1e8);

        vm.expectRevert(abi.encodeWithSelector(Minter.NotWhitelisted.selector, address(this)));
        minter.mint(address(this), 1e8);
        assertEq(hil.totalSupply(), 0, "nothing minted");
    }
}

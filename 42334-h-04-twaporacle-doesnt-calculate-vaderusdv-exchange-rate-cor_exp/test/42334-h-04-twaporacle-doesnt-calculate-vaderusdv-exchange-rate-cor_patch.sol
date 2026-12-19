// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TwapOracle.vaderUSDV
// scales the TWAP ratio by 10 ** token.decimals() instead of by decimals(), as
// WatchPug recommended in Code4rena H-04. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/42334-h-04-twaporacle-doesnt-calculate-vaderusdv-exchange-rate-cor.sol";

// Patch verification for finding 42334 (TwapOracle multiplies by the decimal
// count). The control (the over-mint succeeds on the original code) is the PoC's
// own test, test/42334-h-04-twaporacle-doesnt-calculate-vaderusdv-exchange-rate-cor_exp.sol.
//
// Run offline: forge test --offline -vv
contract Vader42334PatchTest is Test {
    /// Same Exploit, patched oracle: the 1:1 quote is 1e18, so run()'s check that
    /// the rate is 18 reverts and the over-mint is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 vader = e.vader();
        MockERC20 usdv = e.usdv();
        TwapOracle oracle = e.oracle();
        USDVMinter minter = e.minter();

        assertEq(vader.balanceOf(address(e)), 1e18, "setup: one VADER");
        assertEq(usdv.balanceOf(address(e)), 0, "setup: no USDV");
        assertEq(oracle.vaderUSDV(address(vader), 1e18, 1e18), 1e18, "patched rate is 1e18");

        vm.expectRevert(bytes("bad rate must be decimal count"));
        e.run();

        // Rolled back to the constructor: the attacker still holds the one VADER
        // and has minted no USDV.
        assertEq(vader.balanceOf(address(e)), 1e18, "VADER not consumed");
        assertEq(vader.balanceOf(address(minter)), 0, "minter holds no VADER");
        assertEq(usdv.balanceOf(address(e)), 0, "no USDV minted");
        assertEq(usdv.totalSupply(), 0, "USDV supply unchanged");

        // Same mint path without the PoC's buggy-rate requires: one VADER mints
        // one USDV, not 1e36 / 18.
        vm.startPrank(address(e));
        vader.approve(address(minter), 1e18);
        uint256 minted = minter.mintUSDV(1e18);
        vm.stopPrank();

        assertEq(minted, 1e18, "one VADER mints one USDV");
        assertEq(usdv.balanceOf(address(e)), 1e18, "attacker USDV is 1:1");
        assertEq(usdv.balanceOf(address(e)) < 1e30, true, "no over-mint");
        assertEq(vader.balanceOf(address(minter)), 1e18, "minter holds the deposited VADER");
    }

    /// An honest user can still quote the TWAP and mint USDV at the 1:1 rate.
    function test_patched_oneToOneMintStillWorks() public {
        MockERC20 vader = new MockERC20("Vader", "VADER", 18);
        MockERC20 usdv = new MockERC20("Vader USD", "USDV", 18);
        TwapOracle oracle = new TwapOracle();
        USDVMinter minter = new USDVMinter(vader, usdv, oracle);

        uint256 rate = oracle.vaderUSDV(address(vader), 1e18, 1e18);
        assertEq(rate, 1e18, "1:1 18-decimal market quotes 1e18");
        assertEq(oracle.correctVaderUSDV(address(vader), 1e18, 1e18), rate, "matches the control formula");

        // A 2:1 ratio still scales: 2e18 USD-sum over 1e18 native is 2e18.
        assertEq(oracle.vaderUSDV(address(vader), 2e18, 1e18), 2e18, "ratio is preserved under the scale");

        vader.mint(address(this), 1e18);
        vader.approve(address(minter), 1e18);
        uint256 out = minter.mintUSDV(1e18);
        assertEq(out, 1e18, "honest mint is 1:1");
        assertEq(usdv.balanceOf(address(this)), 1e18, "user received 1 USDV");
        assertEq(vader.balanceOf(address(minter)), 1e18, "minter received 1 VADER");
        assertEq(vader.balanceOf(address(this)), 0, "user spent the VADER");
    }
}

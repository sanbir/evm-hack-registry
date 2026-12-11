// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StrategyLeverage._undeploy
// scales the 18-decimal withdrawAmount down to USDC's 6 decimals before it transfers,
// the conversion H-04 says the withdraw path is missing. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/49643-h-04-there-are-multiple-issues-with-the-decimal-conversions.sol";

// Patch verification for finding 49643 (BakerFi H-04, 18-decimal withdraw amount paid as raw USDC).
// The control (the overpayment happens on the original code) is the PoC's own test,
// test/49643-h-04-there-are-multiple-issues-with-the-decimal-conversions_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49643PatchTest is Test {
    /// Same run, patched strategy: redeem(1 ether) pays 1e6 raw USDC, so the exploit's
    /// check that it got 1e18 fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usdc usdc = e.usdc();
        StrategyLeverage strategy = e.strategy();

        vm.expectRevert(bytes("got"));
        e.run();

        // Nothing left the strategy: the other depositors' raw USDC and the books are intact.
        assertEq(usdc.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(usdc.balanceOf(address(strategy)), 1000 ether, "strategy keeps its raw USDC");
        assertEq(strategy.totalAssets(), 1000 ether, "books unchanged");
        assertEq(strategy.balanceOf(address(e)), 1000 ether, "share not burned");

        // The same redeem, made directly by the share holder, now pays the fair 1 USDC.
        vm.prank(address(e));
        uint256 got = strategy.redeem(1 ether);
        assertEq(got, 1e6, "1 share pays 1e6 raw = 1 USDC");
        assertEq(usdc.balanceOf(address(e)), 1e6, "holder received 1 USDC");
        assertEq(usdc.balanceOf(address(strategy)), 1000 ether - 1e6, "strategy paid only 1e6");
        assertEq(strategy.totalAssets(), 999 ether, "books retire one 18-decimal token");
        console2.log("patched redeem(1 ether) pays raw USDC");
        console2.log(got);
    }

    /// The patched strategy still serves honest holders: with the vault fully backed in
    /// real USDC units, redeems pay shares * totalAssets / totalSupply in 6 decimals,
    /// and redeeming every share empties the strategy exactly.
    function test_patched_redeemPaysTokenDecimals() public {
        Usdc usdc = new Usdc();
        StrategyLeverage strategy = new StrategyLeverage(usdc);
        // 1000 shares backed by 1500 USDC: share price 1.5, books in 18 decimals.
        strategy.seed(address(this), 1500 ether, 1000 ether);
        usdc.mint(address(strategy), 1500e6);

        assertEq(strategy.redeem(10 ether), 15e6, "10 shares = 15 USDC");
        assertEq(usdc.balanceOf(address(this)), 15e6, "holder paid 15 USDC");
        assertEq(strategy.totalAssets(), 1485 ether, "books: 1500 - 15 tokens");

        assertEq(strategy.redeem(990 ether), 1485e6, "rest of the shares = 1485 USDC");
        assertEq(usdc.balanceOf(address(this)), 1500e6, "holder got the whole 1500 USDC");
        assertEq(usdc.balanceOf(address(strategy)), 0, "strategy emptied exactly");
        assertEq(strategy.totalAssets(), 0, "books at zero");
        assertEq(strategy.totalSupply(), 0, "all shares burned");
    }
}

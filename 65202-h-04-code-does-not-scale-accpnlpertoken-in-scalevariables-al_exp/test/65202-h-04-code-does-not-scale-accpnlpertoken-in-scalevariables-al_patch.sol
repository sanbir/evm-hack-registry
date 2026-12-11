// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.scaleVariables scales
// accPnlPerToken by supply / (supply +- shares) whatever its sign, as Pashov's H-04
// recommendation asks, instead of only when it is negative. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/65202-h-04-code-does-not-scale-accpnlpertoken-in-scalevariables-al.sol";

// Patch verification for finding 65202 (Ostium scaleVariables skips a positive accPnlPerToken).
// The control (settlement pays 20 instead of 10 on the original code) is the PoC's own test,
// test/65202-h-04-code-does-not-scale-accpnlpertoken-in-scalevariables-al_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65202PatchTest is Test {
    /// Same run, patched vault: the 90-token deposit halves accPnlPerToken to 0.05e18,
    /// so the exploit's check that the accumulator stayed at 0.1e18 fails and nothing
    /// is paid to the trader.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        Vault vault = e.vault();
        address trader = address(e.trader());

        vm.expectRevert(bytes("acc not scaled"));
        e.run();

        // The run was rolled back: the trader got nothing, the vault keeps its 100 tokens.
        assertEq(asset.balanceOf(trader), 0, "trader not overpaid");
        assertEq(asset.balanceOf(address(vault)), 100 ether, "vault keeps 100");
        assertEq(vault.totalShares(), 100 ether, "no shares minted");
        assertEq(vault.accPnlPerToken(), 0.1 ether, "acc unchanged");
    }

    /// An honest deposit into the patched vault: the same 90 tokens buy 100 shares,
    /// the accumulator is scaled to 0.05e18 and settlement pays the fair 10, not 20.
    function test_patched_depositKeepsImpliedPnl() public {
        Asset asset = new Asset();
        Trader trader = new Trader();
        Vault vault = new Vault(asset, address(trader));
        asset.mint(address(vault), 100 ether);
        asset.mint(address(this), 90 ether);

        uint256 shares = vault.deposit(90 ether);
        assertEq(shares, 100 ether, "100 shares at price 0.9");
        assertEq(vault.totalShares(), 200 ether, "supply 200");
        assertEq(vault.accPnlPerToken(), 0.05 ether, "acc scaled by 100/200");
        assertEq(asset.balanceOf(address(vault)), 190 ether, "deposit pulled");

        uint256 paid = vault.settle();
        assertEq(paid, 10 ether, "fair settlement");
        assertEq(asset.balanceOf(address(trader)), 10 ether, "trader paid 10");
        assertEq(asset.balanceOf(address(vault)), 180 ether, "depositors keep 180");
        console2.log("patched settlement");
        console2.log(paid);
    }

    /// scaleVariables keeps acc * supply constant in both directions and for both
    /// signs: the withdrawal branch for a positive accumulator, and the negative case
    /// the original code already handled.
    function test_patched_scaleVariablesBothSignsAndDirections() public {
        Asset asset = new Asset();
        Vault vault = new Vault(asset, address(new Trader()));

        // Positive, withdrawal of 50 of 100 shares: 0.1e18 * 100 / 50 = 0.2e18 (0.2 * 50 = 10).
        vault.scaleVariables(50 ether, false);
        assertEq(vault.accPnlPerToken(), 0.2 ether, "positive, withdraw");

        // Negative, deposit of 100 shares onto 100: -0.1e18 * 100 / 200 = -0.05e18 (as before the fix).
        vm.store(address(vault), bytes32(uint256(0)), bytes32(uint256(int256(-0.1 ether))));
        vault.scaleVariables(100 ether, true);
        assertEq(vault.accPnlPerToken(), -0.05 ether, "negative, deposit");

        // Zero stays zero.
        vm.store(address(vault), bytes32(uint256(0)), bytes32(0));
        vault.scaleVariables(100 ether, true);
        assertEq(vault.accPnlPerToken(), 0, "zero");
    }
}

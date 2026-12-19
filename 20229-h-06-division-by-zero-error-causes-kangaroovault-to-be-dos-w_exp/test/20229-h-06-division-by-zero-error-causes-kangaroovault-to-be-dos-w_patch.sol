// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched KangarooVault: getTokenPrice returns 1e18 when totalSupply is 0
// (Code4rena Polynomial H-06). Everything else is the vulnerable file.
import "../patch/src/test/20229-h-06-division-by-zero-error-causes-kangaroovault-to-be-dos-w.sol";

// The control (getTokenPrice reverts and the residual stays locked on the original
// code) is test/20229-h-06-division-by-zero-error-causes-kangaroovault-to-be-dos-w_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract KangarooDivByZeroPatchTest is Test {
    /// Same attack, patched vault: getTokenPrice returns 1e18, so run()'s DoS
    /// check reverts and the residual is not locked.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        KangarooVault vault = exploit.vault();
        MockERC20 susd = exploit.susd();
        uint256 funded = exploit.DEPOSIT() + exploit.RESIDUAL();

        assertEq(susd.balanceOf(address(vault)), 0, "setup: vault empty");
        assertEq(susd.balanceOf(address(exploit)), funded, "setup: exploit funded");
        assertEq(vault.totalSupply(), 0, "setup: no shares");
        assertEq(vault.totalFunds(), 0, "setup: no funds");

        vm.expectRevert(bytes("getTokenPrice did not revert"));
        exploit.run();

        assertEq(susd.balanceOf(address(vault)), 0, "no residual locked");
        assertEq(susd.balanceOf(address(exploit)), funded, "sUSD unchanged");
        assertEq(vault.totalSupply(), 0, "no shares minted");
        assertEq(vault.totalFunds(), 0, "no funds booked");
        assertEq(vault.getTokenPrice(), 1e18, "empty vault still prices at 1e18");
        console2.log("vault sUSD after reverted run", susd.balanceOf(address(vault)));
        console2.log("exploit sUSD after reverted run", susd.balanceOf(address(exploit)));
    }

    /// A full withdrawal, a residual with zero supply, and a new deposit still
    /// price and settle. The new depositor can withdraw the residual.
    function test_patched_zeroSupplyDepositUnlocksResidual() public {
        MockERC20 susd = new MockERC20();
        KangarooVault vault = new KangarooVault(susd);
        address holder = address(0x1234);
        address next = address(0xBEEF);
        uint256 depositAmt = 1e18;
        uint256 residual = 168969;

        susd.mint(address(this), depositAmt * 2 + residual);
        susd.approve(address(vault), type(uint256).max);

        assertEq(vault.getTokenPrice(), 1e18, "empty price");
        vault.initiateDeposit(holder, depositAmt);
        assertEq(vault.balanceOf(holder), depositAmt, "1:1 shares");
        assertEq(vault.totalFunds(), depositAmt);
        assertEq(vault.getTokenPrice(), 1e18, "price with one depositor");

        uint256 payout = vault.withdraw(holder);
        assertEq(payout, depositAmt, "full withdrawal");
        assertEq(susd.balanceOf(holder), depositAmt, "holder paid in full");
        assertEq(vault.totalSupply(), 0, "supply cleared");
        assertEq(vault.totalFunds(), 0, "funds cleared");

        vault.settleResidual(residual);
        assertEq(vault.totalFunds(), residual, "residual booked");
        assertEq(vault.totalSupply(), 0, "still no shares");
        assertEq(vault.getTokenPrice(), 1e18, "zero supply prices at 1e18");
        console2.log("price with residual and zero supply", vault.getTokenPrice());

        vault.initiateDeposit(next, depositAmt);
        assertEq(vault.balanceOf(next), depositAmt, "new shares minted");
        assertEq(vault.totalSupply(), depositAmt, "supply restored");
        assertEq(vault.totalFunds(), depositAmt + residual, "funds include residual");
        assertEq(vault.getTokenPrice(), depositAmt + residual, "live price includes residual");

        uint256 recovered = vault.withdraw(next);
        assertEq(recovered, depositAmt + residual, "deposit plus residual withdrawn");
        assertEq(susd.balanceOf(next), depositAmt + residual, "next holder paid");
        assertEq(susd.balanceOf(address(vault)), 0, "vault empty");
        assertEq(vault.totalSupply(), 0, "supply back to zero");
        assertEq(vault.totalFunds(), 0, "funds back to zero");
        console2.log("recovered sUSD", recovered);
    }
}

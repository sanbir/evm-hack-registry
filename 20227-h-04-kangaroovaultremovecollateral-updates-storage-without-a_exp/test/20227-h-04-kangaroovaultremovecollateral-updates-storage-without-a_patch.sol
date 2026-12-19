// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: removeCollateral calls EXCHANGE.removeCollateral after the
// accounting updates, the mitigation from Code4rena H-04. The Exploit and the
// rest of the file are unchanged, including the requires that assert the bug.
import "../patch/src/test/20227-h-04-kangaroovaultremovecollateral-updates-storage-without-a.sol";

/// Patch verification for Code4rena Polynomial H-04.
/// The control (the removal strands collateral on the original code) is
/// test/20227-h-04-kangaroovaultremovecollateral-updates-storage-without-a_exp.sol.
///
/// Run offline from this folder: forge test --offline -vv
contract RemoveCollateralNoOpPatchTest is Test {
    /// Same attack, patched vault: removeCollateral returns the 1e18, so the
    /// PoC's require that the vault received nothing reverts and the run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 susd = exploit.susd();
        KangarooVault vault = exploit.vault();
        Exchange exchange = exploit.exchange();

        assertEq(susd.balanceOf(address(vault)), exploit.DEPOSIT(), "setup: vault holds LP capital");
        assertEq(susd.balanceOf(address(exchange)), 0, "setup: exchange empty");

        vm.expectRevert(bytes("vault wrongly received removed collateral"));
        exploit.run();

        assertEq(susd.balanceOf(address(vault)), exploit.DEPOSIT(), "vault still holds 3e18");
        assertEq(susd.balanceOf(address(exchange)), 0, "nothing stranded in the exchange");
        assertEq(vault.usedFunds(), 0, "accounting rolled back");
        (, , uint256 totalColl,) = vault.positionData();
        assertEq(totalColl, 0, "position collateral rolled back");

        emit log_named_uint("vault sUSD after reverted run", susd.balanceOf(address(vault)));
        emit log_named_uint("exchange sUSD after reverted run", susd.balanceOf(address(exchange)));
    }

    /// An honest removal pulls sUSD back, keeps the books in line with the
    /// Exchange, and close returns the rest so the vault ends with its full deposit.
    function test_patched_removeReturnsCollateralAndCloseRecoversAll() public {
        Exploit exploit = new Exploit();
        MockERC20 susd = exploit.susd();
        KangarooVault vault = exploit.vault();
        Exchange exchange = exploit.exchange();
        uint256 deposit = exploit.DEPOSIT();
        uint256 remove = exploit.REMOVE();

        vm.startPrank(address(exploit));
        vault.openPosition(1, exploit.SHORT_AMOUNT());
        vault.addCollateral(deposit);
        assertEq(susd.balanceOf(address(vault)), 0, "posted");
        assertEq(susd.balanceOf(address(exchange)), deposit, "exchange custodies deposit");
        assertEq(vault.usedFunds(), deposit, "usedFunds after add");

        // minColl = 1e18 * 1.0 * 1.2 = 1.2e18. Removing the whole 3e18 fails the
        // health check; the position would be left undercollateralized.
        vm.expectRevert(bytes(""));
        vault.removeCollateral(deposit);

        vault.removeCollateral(remove);
        (, , uint256 totalColl,) = vault.positionData();
        assertEq(totalColl, deposit - remove, "books decremented");
        assertEq(vault.usedFunds(), deposit - remove, "usedFunds matches books");
        assertEq(susd.balanceOf(address(vault)), remove, "1e18 returned to the vault");
        assertEq(susd.balanceOf(address(exchange)), deposit - remove, "exchange keeps 2e18");

        vault.closePosition();
        vm.stopPrank();

        assertEq(susd.balanceOf(address(vault)), deposit, "close returns the remaining 2e18");
        assertEq(susd.balanceOf(address(exchange)), 0, "exchange empty after close");
        assertEq(vault.usedFunds(), 0, "usedFunds cleared");
        (, , uint256 collAfter,) = vault.positionData();
        assertEq(collAfter, 0, "position closed");

        emit log_named_uint("returned on remove", remove);
        emit log_named_uint("vault sUSD after close", susd.balanceOf(address(vault)));
        emit log_named_uint("exchange sUSD after close", susd.balanceOf(address(exchange)));
    }
}

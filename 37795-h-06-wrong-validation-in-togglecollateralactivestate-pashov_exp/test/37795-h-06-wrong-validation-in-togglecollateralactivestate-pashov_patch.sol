// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TradingStorage.toggleCollateralActiveState
// reverts with DoesntExist only when precision == 0 (an empty slot), the fix Pashov Audit Group
// recommends for H-06. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/37795-h-06-wrong-validation-in-togglecollateralactivestate-pashov.sol";

// Patch verification for finding 37795 (toggleCollateralActiveState reverts for every added collateral).
// The control (the toggle reverts and the 1000-unit trade opens on the original code) is the PoC's
// own test, test/37795-h-06-wrong-validation-in-togglecollateralactivestate-pashov_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37795PatchTest is Test {
    /// Same run, patched TradingStorage: the toggle no longer reverts, so the exploit's check that
    /// it reverted fails and the whole run is rolled back. Replaying the same steps by hand shows
    /// the toggle now clears isActive and the 1000-unit openTrade is refused.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TradingStorage trading = e.trading();
        Collat token = e.token();

        vm.expectRevert(bytes("toggle should revert"));
        e.run();

        // The run was rolled back: no trade, no collateral in trading storage.
        assertFalse(e.toggleReverted(), "toggleReverted not set");
        assertEq(e.opened(), 0, "nothing opened");
        assertEq(trading.openCollateral(), 0, "openCollateral 0");
        assertEq(token.balanceOf(address(trading)), 0, "vault empty");

        // The same steps outside the exploit: governance's toggle now disables the collateral.
        trading.addCollateral(1, 1e18);
        trading.toggleCollateralActiveState(1);
        (uint256 precision, bool active) = trading.collaterals(1);
        assertEq(precision, 1e18, "precision kept");
        assertFalse(active, "collateral disabled");

        // And the 1000-unit trade the toggle was meant to stop is refused.
        token.mint(address(this), 1000 ether);
        token.approve(address(trading), 1000 ether);
        vm.expectRevert(bytes("inactive"));
        trading.openTrade(1, 1000 ether);
        assertEq(trading.openCollateral(), 0, "no trade");
        assertEq(token.balanceOf(address(trading)), 0, "vault holds 0");
        assertEq(token.balanceOf(address(this)), 1000 ether, "trader keeps 1000");
        console2.log("patched: isActive after toggle", active);
        console2.log("patched: vault balance after refused open", token.balanceOf(address(trading)));
    }

    /// The toggle still works both ways and still rejects a collateral that was never added:
    /// disable, re-enable, trade again, and DoesntExist for an empty index.
    function test_patched_toggleDisablesAndReenablesCollateral() public {
        Collat token = new Collat();
        TradingStorage trading = new TradingStorage(token);
        trading.addCollateral(1, 1e18);

        // An index that was never added (precision 0) still reverts with DoesntExist.
        vm.expectRevert(TradingStorage.DoesntExist.selector);
        trading.toggleCollateralActiveState(2);
        (uint256 p2, bool a2) = trading.collaterals(2);
        assertEq(p2, 0, "empty slot untouched");
        assertFalse(a2, "empty slot stays inactive");

        token.mint(address(this), 300 ether);
        token.approve(address(trading), 300 ether);

        // Active collateral: trades open.
        trading.openTrade(1, 100 ether);
        assertEq(trading.openCollateral(), 100 ether, "first trade");

        // Disable: trades are refused.
        trading.toggleCollateralActiveState(1);
        (, bool active) = trading.collaterals(1);
        assertFalse(active, "disabled");
        vm.expectRevert(bytes("inactive"));
        trading.openTrade(1, 100 ether);

        // Re-enable: trades open again.
        trading.toggleCollateralActiveState(1);
        (, active) = trading.collaterals(1);
        assertTrue(active, "re-enabled");
        trading.openTrade(1, 200 ether);
        assertEq(trading.openCollateral(), 300 ether, "second trade");
        assertEq(token.balanceOf(address(trading)), 300 ether, "vault holds both trades");
    }
}

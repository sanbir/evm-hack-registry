// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LiquidationLib.liquidationReward
// takes the collateral's decimals and rescales the 18-decimal result to them, and
// CollateralVault.liquidate passes token.decimals(), as in Cryptex PR 9 (tcapv2.0).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/40209-calculating-liquidationreward-without-considering-collateral.sol";

// Patch verification for finding 40209 (liquidationReward ignores collateral decimals).
// The control (the vault overpays on the original code) is the PoC's own test,
// test/40209-calculating-liquidationreward-without-considering-collateral_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40209PatchTest is Test {
    /// Same run, patched code: the reward for 1 TCAP at $1 against $1 USDC is 1e6, not 1e18,
    /// so the exploit's check that it was paid the 18-decimal amount fails and the run is
    /// rolled back. The vault keeps its 1e18 raw USDC units.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken usdc = e.usdc();
        CollateralVault vault = e.vault();
        assertEq(usdc.balanceOf(address(vault)), 1e18, "seeded");

        vm.expectRevert(bytes("buggy reward"));
        e.run();

        assertEq(usdc.balanceOf(address(vault)), 1e18, "vault keeps its collateral");
        assertEq(usdc.balanceOf(address(e)), 0, "liquidator paid nothing");
        assertEq(e.paid(), 0, "no payout recorded");

        // The same liquidation, issued directly: the reward is the fair 6-decimal 1e6.
        uint256 reward = e.lib().liquidationReward(1e18, 1e18, 1e18, 0, usdc.decimals());
        assertEq(reward, 1e6, "fair reward");
        console2.log("patched reward (raw USDC units) for 1 TCAP");
        console2.log(reward);
    }

    /// The patched liquidation still pays honest liquidators the right amount: price,
    /// penalty and collateral decimals all scale the reward, and an 18-decimal collateral
    /// is paid exactly what the old formula paid.
    function test_patched_liquidationPaysFairReward() public {
        LiquidationLib lib = new LiquidationLib();

        // 6-decimal collateral (USDC-like) at $1.
        MockToken usdc = new MockToken("USDC", 6);
        CollateralVault vault6 = new CollateralVault(usdc, lib);
        usdc.mint(address(vault6), 10_000e6);

        uint256 r1 = vault6.liquidate(1e18, 1e18, 1e18, 0);
        assertEq(r1, 1e6, "1 TCAP at $1 -> 1 USDC");
        assertEq(usdc.balanceOf(address(this)), 1e6, "paid");

        // 10% penalty: 1.1 USDC.
        uint256 r2 = vault6.liquidate(1e18, 1e18, 1e18, 0.1e18);
        assertEq(r2, 1.1e6, "penalty applied");

        // TCAP at $3000, collateral at $1: 3000 USDC for 1 TCAP.
        uint256 r3 = vault6.liquidate(1e18, 3000e18, 1e18, 0);
        assertEq(r3, 3000e6, "price scaled");
        assertEq(usdc.balanceOf(address(this)), 1e6 + 1.1e6 + 3000e6, "all paid");
        assertEq(usdc.balanceOf(address(vault6)), 10_000e6 - (1e6 + 1.1e6 + 3000e6), "vault debited by exactly the rewards");

        // 18-decimal collateral (WETH-like) at $2000: the reward is unchanged by the fix.
        MockToken weth = new MockToken("WETH", 18);
        CollateralVault vault18 = new CollateralVault(weth, lib);
        weth.mint(address(vault18), 10e18);
        uint256 r4 = vault18.liquidate(1e18, 3000e18, 2000e18, 0.1e18);
        uint256 oldFormula = uint256(1e18) * 3000e18 * (1e18 + 0.1e18) / 2000e18 / 1e18;
        assertEq(r4, oldFormula, "18 decimals: same as before");
        assertEq(r4, 1.65e18, "1 TCAP at $3000 + 10% -> 1.65 WETH at $2000");
        assertEq(weth.balanceOf(address(this)), 1.65e18, "paid");
    }
}

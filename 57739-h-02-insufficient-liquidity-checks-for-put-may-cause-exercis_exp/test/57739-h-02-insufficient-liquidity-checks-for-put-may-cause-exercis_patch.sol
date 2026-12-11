// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OperationalTreasury
// tracks the USD locked by open PUTs per payout token (`lockedPutUSD`) and
// `_checkEnoughLiquidity` also requires the PUT's own `buyToken` balance to cover
// it, as Pashov's recommendation asks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {Exploit, OperationalTreasury, MiniStable, MarkerToken} from
    "../patch/src/test/57739-h-02-insufficient-liquidity-checks-for-put-may-cause-exercis.sol";

// Patch verification for finding 57739 (Hyperhyper H-02). The control (the attack
// succeeds on the original code) is the PoC's own test,
// test/57739-h-02-insufficient-liquidity-checks-for-put-may-cause-exercis_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57739PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched treasury: the USDC PUT cannot be opened against a pool
    /// that holds 0 USDC, so no unexercisable position (and no stranded payout) exists.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OperationalTreasury treasury = e.treasury();
        MiniStable usdc = e.usdc();

        // NotEnoughLiquidityPut(sizeUSD = 3500e18, availableBuyToken = 0, lockedBuyToken = 0)
        vm.expectRevert(abi.encodeWithSelector(OperationalTreasury.NotEnoughLiquidityPut.selector, 3500e18, 0, 0));
        e.run();

        // No position was opened and nothing was locked or stranded.
        assertEq(treasury.nextId(), 0, "no PUT opened");
        assertEq(treasury.lockedUSD(), 0, "nothing locked");
        assertEq(treasury.lockedPutUSD(address(usdc)), 0, "nothing locked against USDC");
        assertFalse(e.openedDespiteNoUSDC(), "PUT did not open");
        assertFalse(e.exerciseReverted(), "no exercise attempted");
        assertEq(e.marker().balanceOf(SINK), 0, "no stranded payout");
    }

    /// A PUT whose payout token is in the pool still opens and exercises normally:
    /// the holder is paid its 500 USDC.
    function test_patched_fundedPutOpensAndPaysOut() public {
        MiniStable usdc = new MiniStable("USD Coin", "USDC", 18);
        MiniStable usdxl = new MiniStable("USD Hyperliquid", "USDXL", 18);
        OperationalTreasury treasury = new OperationalTreasury(address(usdc), address(usdxl));
        treasury.seedPool(address(usdc), 3500e18);
        usdc.mint(address(treasury), 3500e18);

        uint256 id = treasury.openPut(3500e18, address(usdc), 1e18, 3500e8);
        assertEq(id, 1, "PUT opened");
        assertEq(treasury.lockedPutUSD(address(usdc)), 3500e18, "locked against USDC");
        assertEq(treasury.lockedUSD(), 3500e18, "total lock unchanged");

        uint256 pnl = treasury.exercise(id, 3000e8);
        assertEq(pnl, 500e18, "500 USDC in the money");
        assertEq(usdc.balanceOf(address(this)), 500e18, "holder paid");
        assertEq(treasury.poolAmountOf(address(usdc)), 3000e18, "USDC pool debited");
    }

    /// The new check is per payout token, not a blanket block: in the exploit's
    /// pool (0 USDC, 3500 USDXL) a PUT paying out in USDXL still opens, and a second
    /// USDXL PUT beyond the USDXL balance is refused.
    function test_patched_putLimitIsPerPayoutToken() public {
        MiniStable usdc = new MiniStable("USD Coin", "USDC", 18);
        MiniStable usdxl = new MiniStable("USD Hyperliquid", "USDXL", 18);
        OperationalTreasury treasury = new OperationalTreasury(address(usdc), address(usdxl));
        treasury.seedPool(address(usdxl), 3500e18);
        usdxl.mint(address(treasury), 3500e18);

        treasury.openPut(2000e18, address(usdxl), 1e18, 2000e8);
        assertEq(treasury.lockedPutUSD(address(usdxl)), 2000e18, "USDXL lock");

        vm.expectRevert(
            abi.encodeWithSelector(OperationalTreasury.NotEnoughLiquidityPut.selector, 1600e18, 3500e18, 2000e18)
        );
        treasury.openPut(1600e18, address(usdxl), 1e18, 1600e8);

        treasury.openPut(1500e18, address(usdxl), 1e18, 1500e8);
        assertEq(treasury.lockedPutUSD(address(usdxl)), 3500e18, "USDXL fully locked");
        assertEq(treasury.nextId(), 2, "two PUTs open");
    }
}

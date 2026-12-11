// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED synthetic: LiquidityWindow reads the floor through PolicyManager.getBandFloorBps
// instead of ABI-decoding getBandConfig with its own mismatched BandConfig struct.
// The control (the attack succeeding on the original code) is the PoC's own test in
// 64664-...-s_exp.sol, which imports the unpatched file.
import {
    Exploit,
    MiniToken,
    PolicyManager,
    LiquidityWindow
} from "../patch/src/test/64664-abi-struct-mismatch-in-band-config-spearbit-none-buck-labs-s.sol";

contract AbiStructMismatchBandConfigPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant USER = address(0xBEEF);
    uint8 internal constant GREEN_BAND = 0;

    uint256 internal constant TOTAL_SUPPLY = 1_000_000 * 1e6;
    uint256 internal constant CORRECT_FLOOR = (TOTAL_SUPPLY * 100) / 10000; // 10,000 USDC (100 bps)
    uint256 internal constant BUGGY_FLOOR = (TOTAL_SUPPLY * 25) / 10000; //  2,500 USDC ( 25 bps)
    uint256 internal constant DRAIN_AMOUNT = CORRECT_FLOOR - BUGGY_FLOOR; //  7,500 USDC ( 75 bps)

    /// Same attack, patched code: the exploit's run() (same contract, same calls) reverts at
    /// its below-floor refund, and the same refund replayed step by step leaves reserves intact.
    function test_patched_exploitBlocked() public {
        // 1) The PoC's own exploit driver, unchanged, against the patched LiquidityWindow.
        Exploit e = new Exploit();
        vm.expectRevert(bytes("below reserve floor"));
        e.run();
        assertEq(e.attackerDrained(), 0, "exploit drained nothing");

        // 2) The same steps inline, so the victim's balances can be checked after the revert.
        MiniToken reserve = new MiniToken("USD Coin", "USDC", 6);
        PolicyManager pm = new PolicyManager();
        LiquidityWindow lw = new LiquidityWindow(address(pm), address(reserve), TOTAL_SUPPLY, CORRECT_FLOOR);
        reserve.mint(address(lw), CORRECT_FLOOR);

        // The window now reads the real 100 bps floor, not deviationThresholdBps (25).
        assertEq(lw.readFloorBps(GREEN_BAND), 100, "patched window reads the real floorBps");

        vm.expectRevert(bytes("below reserve floor"));
        lw.requestRefund(GREEN_BAND, DRAIN_AMOUNT, ATTACKER);

        assertEq(reserve.balanceOf(ATTACKER), 0, "attacker received nothing");
        assertEq(reserve.balanceOf(address(lw)), CORRECT_FLOOR, "reserves stay at the 10,000 USDC floor");
        assertEq(lw.reserves(), CORRECT_FLOOR, "reserve accounting unchanged");
    }

    /// Honest refunds above the floor still work, and the floor is enforced at exactly 100 bps.
    function test_patched_refundsAboveFloorStillWork() public {
        MiniToken reserve = new MiniToken("USD Coin", "USDC", 6);
        PolicyManager pm = new PolicyManager();
        uint256 startReserves = 3 * CORRECT_FLOOR; // 30,000 USDC
        LiquidityWindow lw = new LiquidityWindow(address(pm), address(reserve), TOTAL_SUPPLY, startReserves);
        reserve.mint(address(lw), startReserves);

        // The dedicated getter returns the value PolicyManager stores in BandConfig.floorBps.
        assertEq(pm.getBandFloorBps(GREEN_BAND), pm.getBandConfig(GREEN_BAND).floorBps, "getter matches struct");

        // A refund that leaves reserves above the floor goes through.
        uint256 paid = lw.requestRefund(GREEN_BAND, 5_000 * 1e6, USER);
        assertEq(paid, 5_000 * 1e6, "refund amount returned");
        assertEq(reserve.balanceOf(USER), 5_000 * 1e6, "user paid");

        // Refunding down to exactly the floor is allowed.
        lw.requestRefund(GREEN_BAND, startReserves - 5_000 * 1e6 - CORRECT_FLOOR, USER);
        assertEq(lw.reserves(), CORRECT_FLOOR, "reserves sit exactly at the 100 bps floor");
        assertEq(reserve.balanceOf(USER), startReserves - CORRECT_FLOOR, "user received everything above the floor");

        // One more unit would go below the floor.
        vm.expectRevert(bytes("below reserve floor"));
        lw.requestRefund(GREEN_BAND, 1, USER);
        assertEq(reserve.balanceOf(address(lw)), CORRECT_FLOOR, "floor protected");
    }
}

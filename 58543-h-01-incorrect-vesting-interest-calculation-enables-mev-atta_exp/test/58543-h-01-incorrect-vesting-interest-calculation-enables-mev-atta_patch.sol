// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LoopVault._vestingInterest()
// returns the still-locked part of the harvested interest, the REMAINING share of the
// vesting window, as Pashov Audit Group recommends. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the sandwich it runs.
import {Exploit, LoopVault, MiniToken} from "../patch/src/test/58543-h-01-incorrect-vesting-interest-calculation-enables-mev-atta.sol";

// Patch verification for finding 58543 (LoopVaults H-01, inverted vesting interest).
// The control (the sandwich captures half the yield on the original code) is the PoC's
// own test, test/58543-h-01-incorrect-vesting-interest-calculation-enables-mev-atta_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58543PatchTest is Test {
    address internal constant VICTIM = address(0xBEEF);
    address internal constant BOT = address(0xB07);
    uint256 internal constant DEPOSIT = 1000e18;
    uint256 internal constant YIELD = 100e18;
    uint256 internal constant VESTING = 1 days;

    /// Same attack, patched vault: the same-block redeem returns exactly the deposit, so the
    /// exploit's own `require(profit > 0)` reverts and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken asset = e.asset();
        LoopVault vault = e.vault();

        vm.expectRevert(bytes("no MEV profit (vesting would be correct)"));
        e.run();

        assertEq(e.profit(), 0, "no profit recorded");
        assertEq(asset.balanceOf(address(e)), 0, "attacker holds nothing");
        assertEq(vault.totalSupply(), 0, "run rolled back");

        // The same sandwich, step by step, with the bot keeping its own state.
        (MiniToken t, LoopVault v) = _fresh();
        _deposit(t, v, VICTIM, DEPOSIT);
        uint256 botShares = _deposit(t, v, BOT, DEPOSIT);
        assertEq(botShares, DEPOSIT, "bot mints 1:1 before the harvest");

        t.mint(address(v), YIELD);
        v.harvest(YIELD);
        assertEq(v.totalAssets(), 2 * DEPOSIT, "fresh interest is fully locked (2000e18, not 2100e18)");

        vm.prank(BOT);
        uint256 out = v.redeem(botShares, BOT);
        assertEq(out, DEPOSIT, "same-block redeem returns exactly the deposit");
        assertEq(t.balanceOf(BOT), DEPOSIT, "bot profit == 0");
        emit log_named_uint("bot redeemed same block", out);

        // The honest holder gets the whole yield once it has vested.
        vm.warp(block.timestamp + VESTING);
        assertEq(v.convertToAssets(v.balanceOf(VICTIM)), DEPOSIT + YIELD, "victim keeps all 100e18 of yield");
        emit log_named_uint("victim assets after vesting", v.convertToAssets(v.balanceOf(VICTIM)));
    }

    /// The vault still works: harvested interest unlocks linearly over the window
    /// (0 -> 50% -> 100%) and a holder who stays through it redeems deposit + yield.
    function test_patched_interestVestsLinearly() public {
        (MiniToken t, LoopVault v) = _fresh();
        uint256 shares = _deposit(t, v, VICTIM, DEPOSIT);
        assertEq(v.totalAssets(), DEPOSIT, "no interest yet");

        t.mint(address(v), YIELD);
        v.harvest(YIELD);
        uint256 t0 = block.timestamp;
        assertEq(v.totalAssets(), DEPOSIT, "t=0: all of the 100e18 is locked");

        vm.warp(t0 + VESTING / 4);
        assertEq(v.totalAssets(), DEPOSIT + YIELD / 4, "t=1/4: 25e18 unlocked");
        vm.warp(t0 + VESTING / 2);
        assertEq(v.totalAssets(), DEPOSIT + YIELD / 2, "t=1/2: 50e18 unlocked");
        vm.warp(t0 + VESTING);
        assertEq(v.totalAssets(), DEPOSIT + YIELD, "t=1: fully vested");
        vm.warp(t0 + 3 * VESTING);
        assertEq(v.totalAssets(), DEPOSIT + YIELD, "stays fully vested");

        vm.prank(VICTIM);
        uint256 out = v.redeem(shares, VICTIM);
        assertEq(out, DEPOSIT + YIELD, "holder redeems deposit + full yield");
        assertEq(t.balanceOf(VICTIM), DEPOSIT + YIELD, "assets paid out");
        assertEq(v.totalSupply(), 0, "all shares burned");
    }

    function _fresh() internal returns (MiniToken t, LoopVault v) {
        t = new MiniToken();
        v = new LoopVault(t, VESTING);
    }

    function _deposit(MiniToken t, LoopVault v, address who, uint256 amount) internal returns (uint256 shares) {
        t.mint(who, amount);
        vm.startPrank(who);
        t.approve(address(v), type(uint256).max);
        shares = v.deposit(amount, who);
        vm.stopPrank();
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MuteBond.deposit() with
// max_buy = true now requires the caller to name the epoch it expects to buy from (in
// the `value` argument, which the max-buy path otherwise ignores) and reverts with
// "Epoch changed" if the epoch rolled. This is the Code4rena H-01 recommendation.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/16038-h-01-bond-max-buyer-might-end-up-buying-the-max-buy-of-the-n.sol";

// Patch verification for finding 16038 (bond max-buyer might buy the next epoch's max).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/16038-h-01-bond-max-buyer-might-end-up-buying-the-max-buy-of-the-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract MuteBondMaxBuyPatchTest is Test {
    uint256 constant MAX_PAYOUT = 100 ether;
    uint256 constant INTENDED = 1 ether;

    address constant FRONTRUNNER = address(0xF00D);
    address constant VICTIM = address(0xB0B);

    MockERC20 lp;
    MockERC20 mute;
    MuteBond bond;

    function setUp() public {
        lp = new MockERC20();
        mute = new MockERC20();
        bond = new MuteBond(lp, mute, MAX_PAYOUT);
    }

    function _fund(address who, uint256 amt) internal {
        lp.mint(who, amt);
        vm.prank(who);
        lp.approve(address(bond), type(uint256).max);
    }

    /// Same attack, patched bond: the frontrunning max buy (epoch 0) goes through and
    /// rolls the epoch, then the victim's stale max buy (still pinned to epoch 0)
    /// reverts with "Epoch changed". The revert unwinds run(), so nothing is bought.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MuteBond b = e.bond();

        vm.expectRevert(bytes("Epoch changed"));
        e.run();

        // The victim never bought the next epoch: no payout, no MUTE, no epoch roll.
        assertEq(e.victimPayout(), 0, "victim bought nothing");
        assertEq(e.mute().balanceOf(address(e)), 0, "no MUTE minted");
        assertEq(b.epoch(), 0, "still epoch 0");
        assertEq(b.lastPayout(), 0, "no deposit recorded");
    }

    /// The same race as separate transactions: the frontrunner's max buy takes the last
    /// 1 wad of epoch 0; the victim's max buy, signed for epoch 0, reverts instead of
    /// buying all 100 wad of epoch 1. The victim keeps its LP and epoch 1 stays untouched.
    function test_patched_staleMaxBuyRevertsAfterEpochRoll() public {
        bond.seedEpochFilled(MAX_PAYOUT - INTENDED);
        _fund(FRONTRUNNER, INTENDED);
        _fund(VICTIM, MAX_PAYOUT);

        // Victim reads the epoch it wants to buy the remainder of.
        uint256 victimEpoch = bond.epoch();
        assertEq(victimEpoch, 0);
        assertEq(bond.maxDeposit(), INTENDED, "1 wad left in epoch 0");

        // Frontrunner's max buy lands first and rolls the epoch.
        vm.prank(FRONTRUNNER);
        assertEq(bond.deposit(0, FRONTRUNNER, true), INTENDED, "frontrunner buys the 1 wad remainder");
        assertEq(bond.epoch(), 1, "epoch rolled");
        assertEq(bond.maxDeposit(), MAX_PAYOUT, "epoch 1 full");

        // Victim's max buy for epoch 0 now reverts.
        vm.prank(VICTIM);
        vm.expectRevert(bytes("Epoch changed"));
        bond.deposit(victimEpoch, VICTIM, true);

        assertEq(mute.balanceOf(VICTIM), 0, "victim got no MUTE");
        assertEq(lp.balanceOf(VICTIM), MAX_PAYOUT, "victim keeps all its LP");
        assertEq(bond.maxDeposit(), MAX_PAYOUT, "epoch 1 untouched");
        assertEq(bond.epoch(), 1);
    }

    /// An honest max buy that names the current epoch still buys exactly that epoch's
    /// remainder, and a max buy for the new epoch buys the new epoch.
    function test_patched_maxBuyForCurrentEpochWorks() public {
        bond.seedEpochFilled(MAX_PAYOUT - INTENDED);
        _fund(VICTIM, INTENDED + MAX_PAYOUT);

        vm.prank(VICTIM);
        assertEq(bond.deposit(0, VICTIM, true), INTENDED, "epoch 0 remainder");
        assertEq(mute.balanceOf(VICTIM), INTENDED);
        assertEq(lp.balanceOf(address(bond)), INTENDED, "1 LP pulled");
        assertEq(bond.epoch(), 1, "epoch 0 exhausted");

        vm.prank(VICTIM);
        assertEq(bond.deposit(1, VICTIM, true), MAX_PAYOUT, "deliberate max buy of epoch 1");
        assertEq(mute.balanceOf(VICTIM), INTENDED + MAX_PAYOUT);
        assertEq(bond.epoch(), 2, "epoch 1 exhausted");
    }

    /// The normal (non-max) buy path is unchanged.
    function test_patched_normalBuyStillWorks() public {
        _fund(VICTIM, 10 ether);

        vm.prank(VICTIM);
        assertEq(bond.deposit(5 ether, VICTIM, false), 5 ether, "payout at 1:1");
        assertEq(mute.balanceOf(VICTIM), 5 ether);
        assertEq(lp.balanceOf(VICTIM), 5 ether, "5 LP pulled");
        assertEq(bond.maxDeposit(), MAX_PAYOUT - 5 ether, "capacity used");
        assertEq(bond.epoch(), 0);

        vm.prank(VICTIM);
        vm.expectRevert(bytes("Bond too small"));
        bond.deposit(1, VICTIM, false);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Minter.updatePeriod() writes
// lastMintedPeriod = currentPeriod after minting, as Pashov's recommendation for C-02 asks.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/58066-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin.sol";

// Patch verification for finding 58066 (KittenSwap C-02: missing lastMintedPeriod update).
// The control (unlimited minting on the original code) is the PoC's own test,
// test/58066-c-02-lack-of-lastmintedperiod-update-allows-unlimited-mintin_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58066PatchTest is Test {
    /// Minter storage slot of currentPeriod (forge inspect Minter storage-layout:
    /// weekly = 0, lastMintedPeriod = 1, currentPeriod = 2). The reduction fixes the
    /// period at 1; the functionality test moves it on to model the next epoch.
    uint256 internal constant CURRENT_PERIOD_SLOT = 2;

    /// Same attack, patched Minter: the first updatePeriod() mints one week and records
    /// period 1, so the second call mints nothing and the exploit's require reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Kitten kitten = e.kitten();
        Minter minter = e.minter();
        address rebase = address(e.rebaseReward());
        address voter = address(e.voter());
        assertEq(kitten.totalSupply(), 0, "setup: no supply");

        vm.expectRevert(bytes("extra mint"));
        e.run();

        // The run was rolled back: no Kitten exists, nothing was over-minted.
        assertEq(kitten.totalSupply(), 0, "no supply after the reverted run");
        assertEq(kitten.balanceOf(rebase), 0, "rebase sink got nothing");
        assertEq(kitten.balanceOf(voter), 0, "voter sink got nothing");
        assertEq(e.mintedExtra(), 0, "no extra emissions");
        assertEq(minter.lastMintedPeriod(), 0, "state rolled back with the revert");

        // The same sequence outside the exploit: one mint, then every repeat is a no-op.
        assertTrue(minter.updatePeriod(), "first call mints");
        for (uint256 i; i < 9; i++) {
            assertFalse(minter.updatePeriod(), "repeat call mints nothing");
        }
        assertEq(kitten.totalSupply(), minter.weekly(), "exactly one week minted");
        assertEq(minter.lastMintedPeriod(), 1, "period 1 recorded");
        console2.log("supply after 10 calls (wei)", kitten.totalSupply());
    }

    /// The patched Minter still mints once in every new period, split half to the rebase
    /// reward and half to the voter.
    function test_patched_mintsOncePerPeriod() public {
        Kitten kitten = new Kitten();
        address rebase = address(new RewardSink());
        address voter = address(new RewardSink());
        Minter minter = new Minter(kitten, rebase, voter);
        kitten.setMinter(address(minter));
        uint256 weekly = minter.weekly();

        // Period 1: one mint, the repeat is a no-op.
        assertTrue(minter.updatePeriod(), "period 1 mints");
        assertFalse(minter.updatePeriod(), "period 1 repeat is a no-op");
        assertEq(kitten.totalSupply(), weekly, "one week in period 1");
        assertEq(kitten.balanceOf(rebase), weekly / 2, "rebase half");
        assertEq(kitten.balanceOf(voter), weekly - weekly / 2, "voter half");
        assertEq(minter.lastMintedPeriod(), 1, "period 1 recorded");

        // Period 2 (the epoch moves on): one more mint, then no-ops again.
        vm.store(address(minter), bytes32(CURRENT_PERIOD_SLOT), bytes32(uint256(2)));
        assertEq(minter.currentPeriod(), 2, "now period 2");
        assertTrue(minter.updatePeriod(), "period 2 mints");
        assertFalse(minter.updatePeriod(), "period 2 repeat is a no-op");
        assertEq(kitten.totalSupply(), weekly * 2, "one week per period");
        assertEq(minter.lastMintedPeriod(), 2, "period 2 recorded");
    }
}

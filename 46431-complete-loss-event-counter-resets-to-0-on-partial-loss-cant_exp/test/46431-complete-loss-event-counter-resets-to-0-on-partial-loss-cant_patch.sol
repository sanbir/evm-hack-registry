// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the partial-loss branch of
// YieldVault.calculateAccum assigns newEvents = previousComplete, the one-line fix Balmy
// shipped in earn-core PR 74. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/46431-complete-loss-event-counter-resets-to-0-on-partial-loss-cant.sol";

// Patch verification for finding 46431 (partial loss resets the complete-loss counter).
// The control (the stale position is paid on the original code) is the PoC's own test,
// test/46431-complete-loss-event-counter-resets-to-0-on-partial-loss-cant_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46431PatchTest is Test {
    uint256 internal constant REFILL = 1000 ether;
    uint256 internal constant SCALED = 999999999999999999998; // 1000 ether scaled by a 1 wei loss

    /// Same run, patched vault: the partial loss keeps completeLossEvents at 4, the stale
    /// position (processed 0) is wiped, and the exploit's check that the counter was reset
    /// to 0 reverts with "reset". The refill stays in the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token asset = e.asset();
        YieldVault vault = e.vault();
        assertEq(vault.completeLossEvents(), 4, "setup: 4 complete losses");
        assertEq(asset.balanceOf(address(vault)), REFILL, "setup: refill");

        vm.expectRevert(bytes("reset"));
        e.run();

        // The run was rolled back: nothing left the vault and the counter is still 4.
        assertEq(asset.balanceOf(address(vault)), REFILL, "refill intact");
        assertEq(asset.balanceOf(address(e)), 0, "stale position paid nothing");
        assertEq(vault.completeLossEvents(), 4, "counter kept");

        // The same steps without the exploit's final checks: the counter survives the
        // partial loss and the stale snapshot is paid 0.
        Token asset2 = new Token();
        YieldVault vault2 = new YieldVault(asset2);
        vault2.seedStalePosition(address(this), REFILL, 0);
        vault2.burnOne();
        vault2.notifyPartialLoss();
        assertEq(vault2.completeLossEvents(), 4, "partial loss keeps 4");
        assertEq(vault2.calculateBalance(address(this)), 0, "stale position wiped");
        vault2.withdraw();
        assertEq(asset2.balanceOf(address(this)), 0, "paid 0");
        assertEq(asset2.balanceOf(address(vault2)), REFILL - 1, "refill stays");
        console2.log("patched completeLossEvents after the partial loss");
        console2.log(vault2.completeLossEvents());
    }

    /// An up-to-date position (processed 4) still takes its share of the partial loss
    /// and withdraws the scaled balance.
    function test_patched_upToDatePositionWithdrawsScaledBalance() public {
        Token asset = new Token();
        YieldVault vault = new YieldVault(asset);
        vault.seedStalePosition(address(this), REFILL, 4);
        vault.burnOne();
        vault.notifyPartialLoss();
        assertEq(vault.completeLossEvents(), 4, "counter kept");
        assertEq(vault.lastBalance(), REFILL - 1, "balance recorded");
        assertEq(vault.calculateBalance(address(this)), SCALED, "scaled by the 1 wei loss");
        vault.withdraw();
        assertEq(asset.balanceOf(address(this)), SCALED, "paid");
        assertEq(asset.balanceOf(address(vault)), 1, "rounding dust");
        console2.log("up-to-date position paid");
        console2.log(asset.balanceOf(address(this)));
    }

    /// The other branches are unchanged: no balance change keeps the counter, and a
    /// complete loss still increments it and wipes positions that missed it.
    function test_patched_otherBranchesUnchanged() public {
        Token asset = new Token();
        YieldVault vault = new YieldVault(asset);
        vault.seedStalePosition(address(this), 1, 4);

        vault.notifyPartialLoss();
        assertEq(vault.completeLossEvents(), 4, "no change keeps 4");
        assertEq(vault.calculateBalance(address(this)), 1, "balance unchanged");

        vault.burnOne(); // the only wei: a complete loss
        vault.notifyPartialLoss();
        assertEq(vault.completeLossEvents(), 5, "complete loss counted");
        assertEq(vault.lossAccum(), type(uint248).max, "loss accum reset");
        assertEq(vault.calculateBalance(address(this)), 0, "position that missed it is wiped");
    }
}

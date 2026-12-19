// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): pushPendingEpoch
// keeps an earlier _pendingEpochs value. A later stale deposit still adds
// assets, but it does not move user settlement past the global mint.
// BalancedVaultFixed is unchanged. The Exploit and its run() are unchanged.
import "../patch/src/test/19152-h-1-balancedvaultsol-loss-of-funds-global-settlement-flywhee.sol";

// Patch verification for finding 19152 (BalancedVault pushPendingEpoch).
// The control (the 50e18 shortfall on the original code) is the PoC's own test,
// test/19152-h-1-balancedvaultsol-loss-of-funds-global-settlement-flywhee_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19152PatchTest is Test {
    /// Same run, patched vault: the second stale deposit leaves the pending epoch
    /// at 2, the user is minted 101e18 at price 1, and run()'s supply-minus-shares
    /// subtraction underflows. Nothing is left short.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BalancedVault vault = e.vault();
        address user = address(e);

        vm.expectRevert(abi.encodeWithSignature("Panic(uint256)", uint256(0x11)));
        e.run();

        // The run was rolled back. The vault is the one the constructor deployed.
        assertEq(vault.epoch(), 1, "epoch unchanged");
        assertEq(vault._totalSupply(), 0, "no supply committed");
        assertEq(vault._balanceOf(user), 0, "no shares committed");
        assertEq(vault._pendingEpochs(user), 0, "no pending epoch committed");
        assertEq(vault._pendingDeposits(user), 0, "no pending assets committed");

        // The same deposits and settlements, without the run's loss subtraction.
        vault.markStale();
        vault.deposit(100 ether, user);
        assertEq(vault._pendingEpochs(user), 2, "first pending epoch is 2");
        vault.settleGlobal();

        vault.markStale();
        vault.deposit(1 ether, user);
        assertEq(vault._pendingEpochs(user), 2, "second deposit does not push the epoch");
        assertEq(vault._pendingDeposits(user), 101 ether, "both deposits are still pending");

        vault.settleGlobal();
        vault.settleAccount(user);
        assertEq(vault.epoch(), 3, "settled in epoch 3");
        assertEq(vault._balanceOf(user), 101 ether, "101e18 assets at price 1");
        assertEq(vault._pendingEpochs(user), 0, "user pending cleared at epoch 3");

        vault.settleGlobal();
        vault.settleAccount(user);
        assertEq(vault._totalSupply(), 100.5 ether, "global mint is 100e18 plus 0.5e18");
        assertEq(vault._balanceOf(user), 101 ether, "epoch 4 does not reprice the deposit");
        assertGt(vault._balanceOf(user), vault._totalSupply() - 50 ether, "user is not short 50e18");

        console2.log("patched user shares");
        console2.log(vault._balanceOf(user));
        console2.log("patched supply");
        console2.log(vault._totalSupply());
    }

    /// An honest stale deposit is minted at its own epoch's price, and a second
    /// deposit in that same stale epoch adds assets without moving the epoch.
    /// After both flywheels advance, the user's shares match the global supply.
    function test_patched_staleDepositSettlesWithSupply() public {
        BalancedVault vault = new BalancedVault();
        address user = address(0xBEEF);

        vault.markStale();
        vault.deposit(100 ether, user);
        assertEq(vault._pendingEpochs(user), 2, "queued for epoch 2");
        assertEq(vault._pendingDeposits(user), 100 ether, "100e18 pending");

        vault.settleGlobal();
        assertEq(vault.epoch(), 2, "epoch 2 stages the deposit");
        assertEq(vault._deposit(), 100 ether, "global bucket holds 100e18");
        assertEq(vault._totalSupply(), 0, "not minted yet");

        vault.settleGlobal();
        vault.settleAccount(user);
        assertEq(vault.epoch(), 3, "epoch 3");
        assertEq(vault._balanceOf(user), 100 ether, "100e18 at price 1");
        assertEq(vault._totalSupply(), 100 ether, "supply matches");
        assertEq(vault._pendingEpochs(user), 0, "pending cleared");

        // Same stale epoch: a second deposit shares the scheduled epoch.
        vault.markStale();
        vault.deposit(40 ether, user);
        vault.deposit(10 ether, user);
        assertEq(vault.epoch(), 3, "still epoch 3");
        assertEq(vault._pendingEpochs(user), 4, "scheduled epoch stays 4");
        assertEq(vault._pendingDeposits(user), 50 ether, "40e18 plus 10e18");
        assertEq(vault._pendingDeposit(), 50 ether, "global pending matches");

        vault.settleGlobal();
        vault.settleAccount(user);
        assertEq(vault.epoch(), 4, "epoch 4 only stages the 50e18");
        assertEq(vault._balanceOf(user), 100 ether, "epoch is not past 4 yet");
        assertEq(vault._deposit(), 50 ether, "global bucket holds the 50e18");

        vault.settleGlobal();
        vault.settleAccount(user);
        assertEq(vault.epoch(), 5, "epoch 5");
        assertEq(vault._balanceOf(user), 125 ether, "100e18 plus 25e18 at price 2");
        assertEq(vault._totalSupply(), 125 ether, "supply matches the user");
        assertEq(vault._pendingDeposits(user), 0, "nothing left pending");

        // A deposit into a fresh epoch (not stale) still records that epoch.
        address other = address(0xCAFE);
        vault.deposit(7 ether, other);
        assertEq(vault._pendingEpochs(other), 5, "current epoch, not epoch + 1");
        assertEq(vault._deposit(), 7 ether, "assets sit in the current global bucket");
        assertEq(vault._pendingDeposit(), 0, "not queued as stale");

        console2.log("honest user shares");
        console2.log(vault._balanceOf(user));
        console2.log("honest supply");
        console2.log(vault._totalSupply());
    }
}

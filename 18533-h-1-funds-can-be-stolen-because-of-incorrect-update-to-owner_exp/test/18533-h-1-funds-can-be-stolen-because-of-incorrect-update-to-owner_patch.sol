// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.enlistInRollover()
// stores ownerToRollOverQueueIndex only when it pushes a new queue item, the fix Y2K
// merged in Earthquake PR 128. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {
    Exploit,
    Asset,
    Vault,
    Filler,
    Victim
} from "../patch/src/test/18533-h-1-funds-can-be-stolen-because-of-incorrect-update-to-owner.sol";

// Patch verification for finding 18533 (Y2K Carousel ownerToRollOverQueueIndex overwrite).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/18533-h-1-funds-can-be-stolen-because-of-incorrect-update-to-owner_exp.sol.
//
// Run: forge test -vv
contract Finding18533PatchTest is Test {
    /// Same attack, patched Vault: the second enlist leaves the index on the attacker's
    /// own slot, so the withdraw of the locked 100e18 reverts AlreadyRollingOver.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        Vault vault = e.vault();
        assertEq(asset.balanceOf(address(e)), 0, "attacker starts with no cash");
        assertEq(vault.ownerToRollOverQueueIndex(address(e)), 1, "own slot before the update");
        assertEq(asset.balanceOf(address(vault)), 201e18, "vault holds attacker + filler + victim");

        vm.expectRevert(Vault.AlreadyRollingOver.selector);
        e.run();

        // Nothing left the vault and the lock is still booked.
        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(asset.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(asset.balanceOf(address(vault)), 201e18, "vault keeps all 201e18");
        assertEq(vault.balanceOf(address(e), 1), 100e18, "attacker's epoch-1 shares intact");
        (uint256 assets, address receiver, uint256 epochId) = vault.rolloverQueue(0);
        assertEq(assets, 100e18, "queue slot 0 still books 100e18");
        assertEq(receiver, address(e), "queue slot 0 is the attacker");
        assertEq(epochId, 1, "queue slot 0 still books epoch 1");
    }

    /// The same re-enlist outside the attack: the index keeps pointing at the caller's
    /// own item, the update is stored there, and the lock check reads it.
    function test_patched_reEnlistUpdatesOwnSlotAndKeepsLock() public {
        Exploit e = new Exploit();
        Vault vault = e.vault();
        assertEq(vault.queueLength(), 2, "attacker + filler queued");

        vm.prank(address(e));
        vault.enlistInRollover(1, 100e18);
        assertEq(vault.ownerToRollOverQueueIndex(address(e)), 1, "index stays on own slot");
        assertEq(vault.queueLength(), 2, "no new item pushed");
        (, address tailReceiver, uint256 tailEpoch) = vault.rolloverQueue(1);
        assertEq(tailReceiver, address(e.filler()), "filler still the tail");
        assertEq(tailEpoch, 2, "filler still on epoch 2");
    }

    /// Honest flow through the patched functions: a new enlist pushes and indexes, a
    /// partial re-enlist updates the same item, and only the unlocked part can be withdrawn.
    function test_patched_enlistUpdateAndWithdrawUnlocked() public {
        Asset token = new Asset();
        Vault vault = new Vault(address(token));
        Filler filler = new Filler();

        token.mint(address(this), 100e18);
        token.approve(address(vault), 100e18);
        vault.deposit(1, 100e18);
        vault.enlistInRollover(1, 100e18);
        assertEq(vault.ownerToRollOverQueueIndex(address(this)), 1, "new item is index 1");

        token.mint(address(filler), 1e18);
        filler.join(vault, token, 2, 1e18);
        assertEq(vault.ownerToRollOverQueueIndex(address(filler)), 2, "filler gets index 2");

        // Lower the rollover to 40e18: the same slot is updated, the index does not move.
        vault.enlistInRollover(1, 40e18);
        assertEq(vault.ownerToRollOverQueueIndex(address(this)), 1, "update keeps index 1");
        (uint256 assets,, uint256 epochId) = vault.rolloverQueue(0);
        assertEq(assets, 40e18, "slot 0 updated to 40e18");
        assertEq(epochId, 1, "slot 0 still epoch 1");

        // 60e18 is free and can be withdrawn; one more wei would dip into the 40e18 lock.
        vault.withdraw(1, 60e18);
        assertEq(token.balanceOf(address(this)), 60e18, "unlocked 60e18 withdrawn");
        vm.expectRevert(Vault.AlreadyRollingOver.selector);
        vault.withdraw(1, 1);
        assertEq(token.balanceOf(address(vault)), 41e18, "40e18 locked + filler 1e18 remain");
    }
}

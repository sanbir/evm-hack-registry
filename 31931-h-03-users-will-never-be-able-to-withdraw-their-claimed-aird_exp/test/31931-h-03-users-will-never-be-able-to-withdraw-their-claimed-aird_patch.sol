// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ERC20Airdrop2.ongoingWithdrawals
// keeps withdrawals open for WITHDRAWAL_GRACE_PERIOD (30 days) after claimEnd + withdrawalWindow,
// as Taiko shipped in taikoxyz/taiko-mono PR #16596. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import {
    ERC20Airdrop2,
    Exploit,
    MockTKO,
    Vault
} from "../patch/src/test/31931-h-03-users-will-never-be-able-to-withdraw-their-claimed-aird.sol";

// Patch verification for finding 31931 (Taiko ERC20Airdrop2 withdrawal window closes at full unlock).
// The control (the claim is stuck on the original code) is the PoC's own test,
// test/31931-h-03-users-will-never-be-able-to-withdraw-their-claimed-aird_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding31931PatchTest is Test {
    uint256 internal constant AMOUNT = 100 ether;
    uint64 internal constant CLAIM_END = 1000;
    uint64 internal constant WINDOW = 1000;
    uint256 internal constant NOW = 1_000_000; // the PoC's block timestamp

    function setUp() public {
        vm.warp(NOW);
    }

    /// Same run, patched airdrop: withdraw no longer reverts after full unlock, so the run's
    /// check that it must revert fails and the whole run rolls back. On the same state the
    /// user then withdraws the full 100 TKO.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockTKO tko = e.tko();
        Vault vault = e.vault();
        ERC20Airdrop2 drop = e.airdrop();

        vm.expectRevert(bytes("withdraw must revert"));
        e.run();

        assertFalse(e.withdrawReverted(), "run rolled back");
        assertEq(tko.balanceOf(address(vault)), 0, "rolled back: nothing minted into the vault");

        // The state run() builds, on the patched code: same closed unlock window, 100 TKO claim.
        tko.mint(address(vault), AMOUNT);
        vault.approve(address(tko), address(drop), AMOUNT);
        drop.seedClaim(address(this), AMOUNT);
        assertTrue(drop.windowClosed(), "block is past claimEnd + withdrawalWindow");
        (, uint256 withdrawable) = drop.getBalance(address(this));
        assertEq(withdrawable, AMOUNT, "fully unlocked");

        drop.withdraw(address(this));

        assertEq(tko.balanceOf(address(this)), AMOUNT, "user receives the full 100 TKO");
        assertEq(tko.balanceOf(address(vault)), 0, "nothing stuck in the vault");
        assertEq(drop.withdrawnAmount(address(this)), AMOUNT, "withdrawn recorded");
        console2.log("patched: user received (wei)", tko.balanceOf(address(this)));
    }

    /// Honest flow on the patched airdrop: linear unlock during the window, the remainder after
    /// full unlock inside the grace period, no double payment, and the window still closes.
    function test_patched_linearUnlockThenRemainderInGracePeriod() public {
        MockTKO tko = new MockTKO();
        Vault vault = new Vault();
        ERC20Airdrop2 drop = new ERC20Airdrop2(address(tko), address(vault), CLAIM_END, WINDOW);
        tko.mint(address(vault), AMOUNT);
        vault.approve(address(tko), address(drop), AMOUNT);
        address alice = makeAddr("alice");
        drop.seedClaim(alice, AMOUNT);

        // Before claimEnd: withdrawals have not started.
        vm.warp(CLAIM_END - 1);
        vm.expectRevert(ERC20Airdrop2.WITHDRAWALS_NOT_ONGOING.selector);
        drop.withdraw(alice);

        // Half way through the window: half unlocked.
        vm.warp(CLAIM_END + WINDOW / 2);
        drop.withdraw(alice);
        assertEq(tko.balanceOf(alice), 50 ether, "half unlocked");

        // One second after full unlock (reverted on the original code): the remaining half.
        vm.warp(uint256(CLAIM_END) + WINDOW + 1);
        drop.withdraw(alice);
        assertEq(tko.balanceOf(alice), AMOUNT, "remainder paid after full unlock");
        assertEq(tko.balanceOf(address(vault)), 0, "vault emptied");

        // A second withdraw pays nothing more.
        drop.withdraw(alice);
        assertEq(tko.balanceOf(alice), AMOUNT, "no double payment");

        // The last second of the grace period still works; the next one is closed.
        uint256 closesAt = uint256(CLAIM_END) + WINDOW + drop.WITHDRAWAL_GRACE_PERIOD();
        vm.warp(closesAt);
        drop.withdraw(alice);
        vm.warp(closesAt + 1);
        vm.expectRevert(ERC20Airdrop2.WITHDRAWALS_NOT_ONGOING.selector);
        drop.withdraw(alice);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OmoRouter.transferFrom
// requires the caller-supplied `from` to be msg.sender, so the router only spends the
// caller's own shares (the intent of Pashov H-02). The Exploit is unchanged.
// OmoRouterFixed is unchanged.
import "../patch/src/test/53320-h-02-the-transferfrom-in-omoroutersol-has-approval-vulnerabi.sol";

// Patch verification for finding 53320 (OmoRouter.transferFrom spends another user's allowance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53320-h-02-the-transferfrom-in-omoroutersol-has-approval-vulnerabi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53320PatchTest is Test {
    string constant REASON = "OmoRouter: from must be the caller";

    /// Same attack, patched router: the steal call passes from = victim while the
    /// caller is the exploit, so the router's check reverts and the victim is not drained.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OmoVault vault = e.vault();
        Victim victim = e.victim();
        OmoRouter router = e.router();

        vm.expectRevert(bytes(REASON));
        e.run();

        // run() rolled back: mint, approval and steal never stuck.
        assertEq(e.taken(), 0, "taken unset after revert");
        assertEq(vault.balanceOf(address(this)), 0, "attacker received nothing");
        assertEq(vault.balanceOf(address(victim)), 0, "mint rolled back with run()");
        assertEq(vault.allowance(address(victim), address(router)), 0, "approval rolled back with run()");
    }

    /// After a completed setup the steal call (from = victim, caller != victim) still
    /// reverts, and the victim keeps the 1000 shares and the unused router allowance.
    function test_patched_victimAllowanceCannotBeSpent() public {
        OmoVault vault = new OmoVault();
        VaultFactory factory = new VaultFactory(address(vault));
        OmoRouter router = new OmoRouter(address(factory));
        Victim victim = new Victim();

        vault.mint(address(victim), 1000);
        victim.approve(vault, address(router), 1000);

        vm.expectRevert(bytes(REASON));
        router.transferFrom(1, address(victim), address(this), 1000);

        assertEq(vault.balanceOf(address(victim)), 1000, "victim still holds 1000");
        assertEq(vault.balanceOf(address(this)), 0, "caller received nothing");
        assertEq(vault.allowance(address(victim), address(router)), 1000, "victim allowance unused");
    }

    /// An honest caller (from == msg.sender) still moves their own approved shares
    /// through the patched router, and only those.
    function test_patched_callerMovesOnlyOwnShares() public {
        OmoVault vault = new OmoVault();
        VaultFactory factory = new VaultFactory(address(vault));
        OmoRouter router = new OmoRouter(address(factory));
        Victim victim = new Victim();

        vault.mint(address(victim), 1000);
        victim.approve(vault, address(router), 1000);
        vault.mint(address(this), 100);
        vault.approve(address(router), 100);

        assertTrue(router.transferFrom(1, address(this), address(0xBEEF), 100), "own transfer succeeds");

        assertEq(vault.balanceOf(address(this)), 0, "caller spent their own 100");
        assertEq(vault.balanceOf(address(0xBEEF)), 100, "only the caller's shares moved");
        assertEq(vault.balanceOf(address(victim)), 1000, "victim untouched");
        assertEq(vault.allowance(address(victim), address(router)), 1000, "victim allowance unused");
        assertEq(vault.allowance(address(this), address(router)), 0, "only the caller allowance was spent");
    }
}

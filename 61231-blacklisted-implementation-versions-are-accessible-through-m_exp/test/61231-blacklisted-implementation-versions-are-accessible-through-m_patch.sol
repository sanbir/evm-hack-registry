// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Factory.migrate now
// requires !blacklisted[version] before setImpl, the check Suzaku shipped in
// VaultFactory.migrate (commit d3f98b8). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61231-blacklisted-implementation-versions-are-accessible-through-m.sol";

// Patch verification for finding 61231 (migrate skips the version blacklist).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61231-blacklisted-implementation-versions-are-accessible-through-m_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61231PatchTest is Test {
    /// Same attack, patched Factory: migrate of blacklisted version 2 reverts,
    /// so the vault never installs that implementation and no DAI is swept.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Dai dai = e.dai();
        Vault vault = e.vault();

        vm.expectRevert(bytes("blacklisted"));
        e.run();

        assertEq(e.swept(), 0, "nothing swept");
        assertEq(dai.balanceOf(address(this)), 0, "caller received nothing");
        assertEq(vault.impl(), address(0), "impl not installed");

        // Same migrate call against a funded vault: the 1,000 stays put.
        dai.mint(address(vault), 1_000e18);
        Factory factory = e.factory();
        vm.expectRevert(bytes("blacklisted"));
        factory.migrate(vault, 2);
        assertEq(dai.balanceOf(address(vault)), 1_000e18, "vault keeps 1000");
        assertEq(vault.impl(), address(0), "impl still unset");
        assertEq(dai.balanceOf(address(this)), 0, "caller still holds nothing");
    }

    /// Honest factory use still works: an allowed version can be created and
    /// migrated, create of version 2 still reverts, and migrate of version 2
    /// leaves the vault's DAI in place.
    function test_patched_migrateAllowedVersionStillWorks() public {
        Dai dai = new Dai();
        Vault vault = new Vault(dai);
        Factory factory = new Factory(dai, false);
        dai.mint(address(vault), 1_000e18);

        assertTrue(factory.create(1), "create allowed version");
        vm.expectRevert(bytes("blacklisted"));
        factory.create(2);

        factory.migrate(vault, 1);
        assertEq(vault.impl(), address(factory.bad()), "allowed migrate installs impl");
        assertEq(dai.balanceOf(address(vault)), 1_000e18, "migrate does not move DAI");

        vm.expectRevert(bytes("blacklisted"));
        factory.migrate(vault, 2);
        assertEq(dai.balanceOf(address(vault)), 1_000e18, "blocked migrate leaves DAI");
        assertEq(vault.impl(), address(factory.bad()), "impl unchanged after blocked migrate");
    }
}

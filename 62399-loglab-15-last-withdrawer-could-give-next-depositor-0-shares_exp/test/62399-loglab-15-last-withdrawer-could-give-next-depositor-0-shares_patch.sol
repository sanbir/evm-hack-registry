// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in Vault.claim the last
// claim no longer adds idle assets to the request. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/62399-loglab-15-last-withdrawer-could-give-next-depositor-0-shares.sol";

// Patch verification for finding 62399 (BasisOS LogarithmVault.claim, last claim pays idle).
// The control (the last claim pays 150 on the original code) is the PoC's own test,
// test/62399-loglab-15-last-withdrawer-could-give-next-depositor-0-shares_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62399PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same run, patched vault: the last claim is paid 100, so the exploit's check that it
    /// was paid 150 fails, the run is rolled back and no idle asset leaves the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("paid 150"));
        e.run();

        // The whole run was rolled back: nothing paid, no EXTRA-IDLE marked.
        assertEq(address(e.asset()), address(0), "run rolled back");
        assertEq(address(e.vault()), address(0), "run rolled back");

        // The same state the exploit builds (150 in the vault, request 100, idle 50):
        // the claimant gets the request and the idle 50 stays in the vault.
        Asset asset = new Asset();
        Vault vault = new Vault(asset);
        asset.mint(address(vault), 150 ether);
        uint256 paid = vault.claim(ATTACKER);
        assertEq(paid, 100 ether, "paid the request only");
        assertEq(asset.balanceOf(ATTACKER), 100 ether, "claimant holds 100");
        assertEq(asset.balanceOf(address(vault)), 50 ether, "idle 50 stays in the vault");
        console2.log("patched last claim pays");
        console2.log(paid);
        console2.log("left in the vault");
        console2.log(asset.balanceOf(address(vault)));
    }

    /// The patched claim still serves an honest last withdrawer: it pays the full request,
    /// records it as executed and paid, and does not raise assetsToClaim with idle assets.
    function test_patched_lastClaimPaysTheRequest() public {
        Asset asset = new Asset();
        Vault vault = new Vault(asset);
        asset.mint(address(vault), 150 ether);
        address user = makeAddr("user");

        assertTrue(vault.isLast(), "this is the last claim");
        uint256 got = vault.claim(user);

        assertEq(got, vault.requested(), "returns the request");
        assertEq(asset.balanceOf(user), 100 ether, "user receives 100");
        assertEq(vault.receiver(), user, "receiver recorded");
        assertEq(vault.executed(), 100 ether, "executed 100");
        assertEq(vault.paid(), 100 ether, "paid 100");
        assertEq(vault.assetsToClaim(), 0, "idle not added to assetsToClaim");
        assertEq(asset.balanceOf(address(vault)), vault.idle(), "the idle 50 remains");
    }
}

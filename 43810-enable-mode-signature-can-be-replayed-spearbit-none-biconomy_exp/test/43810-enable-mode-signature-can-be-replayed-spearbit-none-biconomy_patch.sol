// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Account hashes
// moduleType and userOpHash into the enable-mode digest, as Biconomy shipped in
// Nexus PR 112 (commit 9b0ce25). The Exploit still replays the same signature
// under a second userOpHash; it now previews the digest bound to HASH_A so the
// first (honest) enable still matches what the owner signed.
import {
    Account as NexusAccount,
    Drainer,
    Exploit,
    MiniToken,
    OwnerValidator,
    User
} from "../patch/src/test/43810-enable-mode-signature-can-be-replayed-spearbit-none-biconomy.sol";

// Patch verification for finding 43810 (enable-mode signature can be replayed).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43810-enable-mode-signature-can-be-replayed-spearbit-none-biconomy_exp.sol.
//
// Run offline: forge test --offline -vv
contract EnableModeReplayPatchTest is Test {
    /// Same attack, patched Account: the first enable still installs the module,
    /// then the replay under HASH_B reverts and the 1000 USDC never leaves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        NexusAccount account = e.account();

        vm.expectRevert(bytes("EnableModeSigError"));
        e.run();

        assertEq(token.balanceOf(address(e)), 0, "attacker paid");
        assertEq(e.stolen(), 0, "stolen");
        assertFalse(e.reinstalled(), "reinstalled");
        assertFalse(account.installed(address(e.module())), "module left installed");
        assertEq(token.balanceOf(address(account)), 0, "mint rolled back with the revert");
    }

    /// Honest enable still works: a digest bound to one userOpHash installs the
    /// module, uninstall clears it, the same signature cannot enable a second
    /// userOpHash, and a freshly signed digest for that hash installs again.
    function test_patched_enableModeStillWorks() public {
        MiniToken token = new MiniToken();
        User user = new User();
        OwnerValidator validator = new OwnerValidator(address(user));
        Drainer module = new Drainer(token);
        NexusAccount account = new NexusAccount(validator, token, address(user));

        bytes memory initData = abi.encode(address(this));
        bytes32 hashA = bytes32(uint256(1));
        bytes32 hashB = bytes32(uint256(2));
        bytes memory sig = hex"deadbeef";

        bytes32 digestA = account.preview(address(module), initData, hashA);
        bytes32 digestB = account.preview(address(module), initData, hashB);
        assertTrue(digestA != digestB, "userOpHash must change the digest");

        vm.prank(address(user));
        validator.sign(digestA);

        account.enableMode(address(module), initData, sig, hashA);
        assertTrue(account.installed(address(module)), "first enable");

        vm.prank(address(user));
        account.uninstall(address(module));
        assertFalse(account.installed(address(module)), "uninstalled");

        token.mint(address(account), 1000e18);

        vm.expectRevert(bytes("EnableModeSigError"));
        account.enableMode(address(module), initData, sig, hashB);
        assertEq(token.balanceOf(address(account)), 1000e18, "replay kept funds");
        assertEq(token.balanceOf(address(this)), 0, "replay paid nobody");
        assertFalse(account.installed(address(module)), "replay did not install");

        vm.prank(address(user));
        validator.sign(digestB);
        account.enableMode(address(module), initData, sig, hashB);
        assertTrue(account.installed(address(module)), "honest second enable");
        assertEq(token.balanceOf(address(this)), 1000e18, "installed module can still execute");
        assertEq(token.balanceOf(address(account)), 0, "honest install moved the balance");
    }
}

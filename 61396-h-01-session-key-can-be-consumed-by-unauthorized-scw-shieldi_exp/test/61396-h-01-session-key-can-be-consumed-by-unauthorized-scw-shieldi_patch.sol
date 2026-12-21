// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SessionModule.validate
// accepts a session only when `wallet` is the recorded owner of `key`, the ownership
// check Etherspot shipped in CredibleAccountModule.validateUserOp (fixes-review
// commit 4a48c318). Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi.sol";

// Patch verification for finding 61396 (Shieldify H-01, Etherspot CredibleAccountModule).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61396-h-01-session-key-can-be-consumed-by-unauthorized-scw-shieldi_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61396PatchTest is Test {
    bytes32 constant KEY = keccak256("key1");
    address constant SCW1 = address(0x1111);
    address constant SCW2 = address(0x2222);

    /// Same attack, patched module: SCW2 cannot consume SCW1's session, so run()
    /// reverts on its own `require(harmed, "owner checked")`.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("owner checked"));
        e.run();

        // The revert rolls back run(): the Proof of harm is never recorded.
        assertFalse(e.harmed(), "harm flag unset");

        // Replay the same setup without the exploit's require, to show the harm
        // directly: SCW2's validate is false and SCW1 still owns key1.
        SessionModule m = new SessionModule();
        m.install(KEY, SCW1);
        assertFalse(m.validate(KEY, SCW2), "SCW2 cannot consume SCW1's session");
        assertEq(m.sessionOwner(KEY), SCW1, "SCW1 still owns key1");
        assertTrue(m.validate(KEY, SCW1), "SCW1 can still consume its own session");
    }

    /// Honest flow still works: the owner wallet validates its own installed key.
    /// A different wallet is rejected, and an uninstalled key is rejected.
    function test_patched_ownerWalletStillValidates() public {
        SessionModule m = new SessionModule();
        m.install(KEY, SCW1);

        assertTrue(m.validate(KEY, SCW1), "owner wallet validates");
        assertFalse(m.validate(KEY, SCW2), "other wallet rejected");
        assertFalse(m.validate(keccak256("missing"), SCW1), "uninstalled key rejected");
        assertEq(m.sessionOwner(KEY), SCW1, "owner unchanged");
    }
}

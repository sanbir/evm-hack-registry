// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): validateUserOp
// loads SessionData as storage, so sd.live = false writes the session slot.
// That is the memory-to-storage change Etherspot shipped in commit 7d701fce.
// Everything else is byte-for-byte the vulnerable file, including Exploit.
import "../patch/src/test/61406-c-04-memory-vs-storage-mismatch-renders-session-state-update.sol";

// Patch verification for finding 61406 (validateUserOp cleared live on a
// memory copy). The control (the attack succeeds on the original code) is
// the PoC's own test,
// test/61406-c-04-memory-vs-storage-mismatch-renders-session-state-update_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61406PatchTest is Test {
    /// Same attack, patched module: validation clears storage live, so the
    /// PoC's require(stillLive) reverts and pull never pays the session key.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        CredibleAccountModule module = e.module();
        Wallet wallet = e.wallet();

        vm.expectRevert(bytes("storage live was cleared"));
        e.run();

        assertEq(e.pulled(), 0, "run() recorded no pull");
        assertEq(token.balanceOf(address(e)), 0, "session key received nothing");
        assertEq(token.balanceOf(address(module)), 1000 ether, "module still holds the 1000");

        // Replay the same calls without the PoC's stillLive assertion: live is
        // false after validation, pull reverts, and the 1000 stays locked.
        wallet.touch(module, address(e));
        (bool live,, uint256 locked) = module.sessionData(address(e), address(wallet));
        assertFalse(live, "validation cleared storage live");
        assertEq(locked, 1000 ether, "locked amount unchanged");

        vm.prank(address(e));
        vm.expectRevert(bytes("session dead"));
        module.pull(address(e), address(wallet));

        assertEq(token.balanceOf(address(e)), 0, "session key still holds 0");
        assertEq(token.balanceOf(address(module)), 1000 ether, "module keeps the 1000");
    }

    /// Honest use still works: a live session can pull its 1000, and after
    /// validation the same pull is refused.
    function test_patched_enablePullAndValidateStillWork() public {
        MockERC20 token = new MockERC20();
        CredibleAccountModule module = new CredibleAccountModule(token, false);
        Wallet wallet = new Wallet();
        address sessionKey = address(0xBEEF);
        address laterKey = address(0xCAFE);

        module.enable(sessionKey, address(wallet));
        token.mint(address(module), 1000 ether);
        (bool live,, uint256 locked) = module.sessionData(sessionKey, address(wallet));
        assertTrue(live, "enable sets live");
        assertEq(locked, 1000 ether, "enable locks 1000");

        vm.prank(sessionKey);
        module.pull(sessionKey, address(wallet));
        assertEq(token.balanceOf(sessionKey), 1000 ether, "live session can pull");
        assertEq(token.balanceOf(address(module)), 0, "module paid the live session");

        module.enable(laterKey, address(wallet));
        token.mint(address(module), 1000 ether);
        wallet.touch(module, laterKey);
        (bool laterLive,, uint256 laterLocked) = module.sessionData(laterKey, address(wallet));
        assertFalse(laterLive, "validateUserOp clears live");
        assertEq(laterLocked, 1000 ether, "locked amount still recorded");

        vm.prank(laterKey);
        vm.expectRevert(bytes("session dead"));
        module.pull(laterKey, address(wallet));
        assertEq(token.balanceOf(laterKey), 0, "retired session cannot pull");
        assertEq(token.balanceOf(address(module)), 1000 ether, "module keeps the later 1000");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): burnFrom is removed and
// burn passes msg.sender as `by`, the change on the deployed GachaToken. The Exploit
// still sends the same burnFrom calldata through IGachaTokenV1, because the patched
// token no longer declares that function.
import "../patch/src/test/55404-c-01-unauthorized-access-to-burn-gotcha-token-pashov-audit-g.sol";

// Patch verification for finding 55404 (unauthorized burn of Gotcha tokens).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55404-c-01-unauthorized-access-to-burn-gotcha-token-pashov-audit-g_exp.sol.
//
// Run offline: forge test --offline -vv
contract GachaTokenBurnPatchTest is Test {
    address internal constant VICTIM = address(0xBEEF);
    address internal constant STRANGER = address(0xA11CE);

    /// Same attack, patched token: run() still sends burnFrom(address(0), holder, 1, 100).
    /// That selector is gone, so the call reverts and the credit inside run() rolls back.
    /// Replaying the same calldata after a mint leaves the holder's 100 tokens in place.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        GachaToken token = exploit.token();
        Endgame endgame = exploit.endgame();

        vm.expectRevert(bytes(""));
        exploit.run();

        assertEq(token.balanceOf(VICTIM, 1), 0, "reverted run left no credit and no burn");
        assertEq(token.burned(), 0, "nothing burned");
        assertEq(exploit.afterBurn(), 0, "exploit recorded no burn");

        endgame.mint(token, VICTIM, 1, 100);
        assertEq(token.balanceOf(VICTIM, 1), 100, "holder credited 100");

        vm.prank(address(exploit));
        vm.expectRevert(bytes(""));
        IGachaTokenV1(address(token)).burnFrom(address(0), VICTIM, 1, 100);

        assertEq(token.balanceOf(VICTIM, 1), 100, "holder keeps 100");
        assertEq(token.burned(), 0, "burned stays 0");
    }

    /// Honest flow: Endgame still mints, a stranger cannot burn the holder's tokens
    /// through burn(), and the holder can burn their own.
    function test_patched_holderBurnAndMintStillWork() public {
        Endgame endgame = new Endgame();
        GachaToken token = new GachaToken(address(endgame));

        endgame.mint(token, VICTIM, 1, 100);
        assertEq(token.balanceOf(VICTIM, 1), 100, "mint credited 100");

        vm.prank(STRANGER);
        vm.expectRevert(GachaToken.NotOwnerNorApproved.selector);
        token.burn(VICTIM, 1, 100);
        assertEq(token.balanceOf(VICTIM, 1), 100, "stranger burned nothing");
        assertEq(token.burned(), 0, "burned stays 0");

        vm.prank(VICTIM);
        token.burn(VICTIM, 1, 40);
        assertEq(token.balanceOf(VICTIM, 1), 60, "holder burned 40");
        assertEq(token.burned(), 40, "burned tracks the holder's burn");

        vm.prank(VICTIM);
        token.burn(VICTIM, 1, 60);
        assertEq(token.balanceOf(VICTIM, 1), 0, "holder burned the rest");
        assertEq(token.burned(), 100, "burned is 100");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenVesting.release()
// requires msg.sender == receiver, Zokyo's recommended sanity check. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/44578-tx-sender-can-steal-the-released-tokens-of-any-whitelisted-u.sol";

// Patch verification for finding 44578 (release pays the caller, not the whitelisted receiver).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44578-tx-sender-can-steal-the-released-tokens-of-any-whitelisted-u_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44578PatchTest is Test {
    /// Same attack, patched TokenVesting: a caller that is not the receiver cannot release.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        GilToken token = e.token();
        TokenVesting vest = e.vest();
        address victim = e.VICTIM();

        vm.expectRevert(bytes("not receiver"));
        e.run();

        // Nothing moved: the vesting contract still holds the victim's 1000.
        assertEq(token.balanceOf(address(e)), 0, "caller got nothing");
        assertEq(token.balanceOf(victim), 0, "victim not paid yet");
        assertEq(token.balanceOf(address(vest)), 1000, "vesting keeps 1000");
        assertEq(vest.released(victim), 0, "nothing marked released");
        console2.log("caller received", token.balanceOf(address(e)));
        console2.log("vesting still holds", token.balanceOf(address(vest)));
    }

    /// The whitelisted receiver can still release its own allocation, exactly once.
    function test_patched_receiverReleasesOwnTokens() public {
        Exploit e = new Exploit();
        GilToken token = e.token();
        TokenVesting vest = e.vest();
        address victim = e.VICTIM();

        vm.prank(victim);
        uint256 paid = vest.release(victim);
        assertEq(paid, 1000, "paid");
        assertEq(token.balanceOf(victim), 1000, "receiver holds 1000");
        assertEq(token.balanceOf(address(vest)), 0, "vesting paid out");
        assertEq(vest.released(victim), 1000, "released recorded");

        // A second release has nothing left.
        vm.prank(victim);
        vm.expectRevert(bytes("zero"));
        vest.release(victim);

        // A non-whitelisted account still fails the whitelist check first.
        vm.prank(address(0xCAFE));
        vm.expectRevert(bytes("whitelist"));
        vest.release(address(0xCAFE));
        console2.log("receiver released", token.balanceOf(victim));
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): rebalanceOrderPostHook
// forwards only the output-currency balance increase since the pre-hook snapshot,
// the fix Bunni shipped in commit 44e1192. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/43544-c-05-attacker-can-steal-bids-and-rent-tokens-from-bunnihook.sol";

// Patch verification for finding 43544 (BunniHook rebalance sweeps bids and rents).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43544-c-05-attacker-can-steal-bids-and-rent-tokens-from-bunnihook_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43544PatchTest is Test {
    /// Same attack, patched hook: the post-hook forwards 0, so the PoC's
    /// require(stolen == 1000 ether, "swept") reverts and the bids stay.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.token().balanceOf(address(e.hook())), 1000 ether, "setup: bids on hook");

        vm.expectRevert(bytes("swept"));
        e.run();

        assertEq(e.token().balanceOf(address(e.hook())), 1000 ether, "bids stay on hook");
        assertEq(e.token().balanceOf(address(this)), 0, "attacker got nothing");
        assertEq(e.stolen(), 0, "stolen not recorded");
    }

    /// An honest rebalance still works: snapshot, receive 50 BT1, forward only those 50.
    function test_patched_rebalanceForwardsOnlyReceivedAmount() public {
        BunniToken token = new BunniToken();
        BunniHook hook = new BunniHook();
        token.mint(address(hook), 1000 ether);

        hook.rebalanceOrderPreHook(address(token));
        token.mint(address(hook), 50 ether);

        address hub = address(0xBEEF);
        uint256 out = hook.rebalanceOrderPostHook(address(token), hub);
        assertEq(out, 50 ether, "forwards received amount");
        assertEq(token.balanceOf(hub), 50 ether, "hub got the swap output");
        assertEq(token.balanceOf(address(hook)), 1000 ether, "bids stay");
        assertEq(hook.swept(), 50 ether, "swept records the delta");
    }
}

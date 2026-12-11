// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Precompile.privilegedPull()
// authorizes msg.sender, the address actually calling the precompile, instead of the
// code address the caller passes in. This is the change Kakarot shipped in PR #1567
// (whitelist the caller's ADDRESS, drop the code-address check). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/45168-h-01-unauthorized-contracts-can-bypass-precompile-authorizat.sol";

// Patch verification for finding 45168 (precompile allowlist keyed on the caller code address).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45168-h-01-unauthorized-contracts-can-bypass-precompile-authorizat_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45168PatchTest is Test {
    /// Same attack, patched precompile: the delegatecall into the listed code calls the
    /// precompile from the Exploit's own address, which is not listed, so the pull reverts,
    /// the delegatecall fails and run() reverts. The precompile keeps all 1000 units.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        Precompile pre = e.pre();
        assertEq(asset.balanceOf(address(pre)), 1000, "setup: precompile custody");

        vm.expectRevert(bytes("delegatecall"));
        e.run();

        assertEq(asset.balanceOf(address(pre)), 1000, "precompile keeps its 1000");
        assertEq(asset.balanceOf(address(e)), 0, "unauthorized contract got nothing");
        assertEq(e.pulled(), 0, "nothing recorded as pulled");
        console2.log("precompile custody after attack", asset.balanceOf(address(pre)));
        console2.log("exploit balance after attack", asset.balanceOf(address(e)));
    }

    /// The listed contract still works when it calls the precompile itself: its own address
    /// is on the allowlist, so pull() moves the requested amount to the recipient.
    function test_patched_listedContractStillPulls() public {
        Asset asset = new Asset();
        Precompile pre = new Precompile(asset);
        Whitelisted listed = new Whitelisted(pre);
        asset.mint(address(pre), 1000);
        pre.allow(address(listed));

        address user = makeAddr("user");
        vm.prank(user);
        listed.pull(user, 400);

        assertEq(asset.balanceOf(user), 400, "listed code pulled for the user");
        assertEq(asset.balanceOf(address(pre)), 600, "custody reduced by 400");
        assertEq(pre.guardedPull(address(listed), 400), 400, "listed execution address quotes in full");
        console2.log("user received", asset.balanceOf(user));
    }

    /// Naming the listed code address no longer helps an unlisted caller: a direct call that
    /// passes the listed contract as `callerCode` is rejected because msg.sender is not listed.
    function test_patched_spoofedCodeAddressRejected() public {
        Asset asset = new Asset();
        Precompile pre = new Precompile(asset);
        Whitelisted listed = new Whitelisted(pre);
        asset.mint(address(pre), 1000);
        pre.allow(address(listed));

        address outsider = makeAddr("outsider");
        vm.prank(outsider);
        vm.expectRevert(bytes("unauthorized"));
        pre.privilegedPull(address(listed), outsider, 1000);

        assertEq(asset.balanceOf(address(pre)), 1000, "custody untouched");
        assertEq(asset.balanceOf(outsider), 0, "outsider got nothing");
    }
}

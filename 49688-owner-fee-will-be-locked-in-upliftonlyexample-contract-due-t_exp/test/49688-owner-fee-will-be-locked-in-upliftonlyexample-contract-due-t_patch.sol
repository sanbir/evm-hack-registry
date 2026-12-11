// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UpliftOnlyExample.onAfterSwap
// sends the owner fee to `owner` instead of `address(this)`, as the finding recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import {Exploit, FeeToken, Vault, UpliftOnlyExample} from
    "../patch/src/test/49688-owner-fee-will-be-locked-in-upliftonlyexample-contract-due-t.sol";

// Patch verification for finding 49688 (UpliftOnlyExample locks the owner fee in itself).
// The control (the fee is locked on the original code) is the PoC's own test,
// test/49688-owner-fee-will-be-locked-in-upliftonlyexample-contract-due-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding49688PatchTest is Test {
    /// Same run, patched hook: the 1 token fee goes to the owner, so the exploit's check
    /// that the hook holds the fee fails and nothing is left in the hook.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FeeToken token = e.feeToken();
        UpliftOnlyExample hook = e.hook();
        Vault vault = e.vault();
        address owner = e.owner();

        vm.expectRevert(bytes("fee locked in hook"));
        e.run();

        // The run was rolled back: nothing ever reached the hook.
        assertEq(token.balanceOf(address(hook)), 0, "hook holds nothing");

        // The same swap outside the exploit's require: the fee reaches the owner.
        hook.onAfterSwap(address(token), 1 ether);
        assertEq(token.balanceOf(address(hook)), 0, "hook still empty");
        assertEq(token.balanceOf(owner), 1 ether, "owner received the fee");
        assertEq(token.balanceOf(address(vault)), 0, "vault paid the fee");
        console2.log("patched: owner balance", token.balanceOf(owner));
        console2.log("patched: hook balance", token.balanceOf(address(hook)));
    }

    /// The patched hook still charges fees on every swap and pays each one to the owner;
    /// a zero fee moves nothing.
    function test_patched_feesAccrueToOwnerAcrossSwaps() public {
        FeeToken token = new FeeToken();
        Vault vault = new Vault(token);
        address owner = address(0x0A11E5);
        UpliftOnlyExample hook = new UpliftOnlyExample(vault, owner);
        token.mint(address(vault), 3 ether);

        hook.onAfterSwap(address(token), 0);
        assertEq(token.balanceOf(owner), 0, "zero fee: nothing sent");
        assertEq(token.balanceOf(address(vault)), 3 ether, "zero fee: vault untouched");

        hook.onAfterSwap(address(token), 1 ether);
        hook.onAfterSwap(address(token), 2 ether);
        assertEq(token.balanceOf(owner), 3 ether, "owner collected both fees");
        assertEq(token.balanceOf(address(hook)), 0, "hook never holds fees");
        assertEq(token.balanceOf(address(vault)), 0, "vault paid both fees");
        assertEq(hook.owner(), owner, "owner unchanged");
    }
}

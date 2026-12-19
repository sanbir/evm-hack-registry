// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UniActionPolicy.check
// takes ParamRule storage and is not view, the fix Rhinestone shipped in PR 76.
// checkAction now passes the stored rule. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/42095-uniactionpolicy-does-not-persist-usages-cantina-none-biconom.sol";

// Patch verification for finding 42095 (UniActionPolicy usage not stored).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42095-uniactionpolicy-does-not-persist-usages-cantina-none-biconom_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding42095PatchTest is Test {
    /// Same attack, patched policy: the first spend stores used = 60, the second
    /// spend fails the 100 USD limit, and run() reverts with limit.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("limit"));
        e.run();

        // run() reverts as a whole, so the mint and the first spend are rolled back.
        assertEq(e.usd().balanceOf(address(e)), 0, "spender received nothing");
        assertEq(e.usd().balanceOf(address(e.account())), 0, "mint rolled back with the revert");
        assertEq(e.policy().used(address(e.account())), 0, "usage rolled back with the revert");
    }

    /// Honest session flow: a 60 USD spend is stored, a second 60 USD spend is
    /// refused, a later 40 USD spend uses the remaining budget, and 60 USD stays
    /// in the account after the refused call.
    function test_patched_usagePersistsAndLimitHolds() public {
        Usd usd = new Usd();
        UniActionPolicy policy = new UniActionPolicy();
        SmartAccount account = new SmartAccount(IActionPolicy(address(policy)), usd);
        usd.mint(address(account), 120 ether);
        policy.initialize(address(account), 100 ether);

        account.spend(60 ether);
        assertEq(policy.used(address(account)), 60 ether, "first spend stored");
        assertEq(usd.balanceOf(address(this)), 60 ether, "only 60 so far");
        assertEq(usd.balanceOf(address(account)), 60 ether, "60 stayed after the first spend");

        vm.expectRevert(bytes("limit"));
        account.spend(60 ether);

        assertEq(usd.balanceOf(address(this)), 60 ether, "second spend moved nothing");
        assertEq(usd.balanceOf(address(account)), 60 ether, "60 stayed under the limit");
        assertEq(policy.used(address(account)), 60 ether, "used stayed 60");

        account.spend(40 ether);
        assertEq(policy.used(address(account)), 100 ether, "remaining 40 stored");
        assertEq(usd.balanceOf(address(this)), 100 ether, "limit fully used");
        assertEq(usd.balanceOf(address(account)), 20 ether, "20 left above the limit");
        assertEq(policy.limitOf(address(account)), 100 ether, "limit unchanged");
    }
}

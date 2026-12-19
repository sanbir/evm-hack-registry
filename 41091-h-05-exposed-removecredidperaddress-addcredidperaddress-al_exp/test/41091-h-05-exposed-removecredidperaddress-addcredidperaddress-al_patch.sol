// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _addCredIdPerAddress and
// _removeCredIdPerAddress are internal, the mitigation in Code4rena Phi H-05.
// The Exploit sends the same calldata as before (it reaches the old selector through
// ICredHelpersV1, because the patched contract no longer has it).
import "../patch/src/test/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al.sol";

// Patch verification for finding 41091 (public cred-id list helpers).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/41091-h-05-exposed-removecredidperaddress-addcredidperaddress-al_exp.sol.
//
// Run offline: forge test --offline -vv
contract PhiExposedCredIdHelpersPatchTest is Test {
    /// Same attack, patched Cred: the strip call hits no function and reverts, so the
    /// victim's list and 10 shares stay put and a later sell still clears them.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Cred cred = e.cred();
        Victim victim = e.victim();

        assertEq(cred.credCount(address(victim)), 1, "setup: credId registered");
        assertEq(cred.shares(address(victim), e.CRED_ID()), 10, "setup: 10 shares");
        assertEq(cred.credAt(address(victim), 0), 1, "setup: list holds cred 1");

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(cred.shares(address(victim), 1), 10, "shares unchanged");
        assertEq(cred.credCount(address(victim)), 1, "list not stripped");
        assertEq(cred.credAt(address(victim), 0), 1, "credId still registered");

        victim.sellAll();
        assertEq(cred.shares(address(victim), 1), 0, "legitimate sell clears shares");
        assertEq(cred.credCount(address(victim)), 0, "legitimate sell clears the list");

        emit log_named_uint("shares after blocked attack", 10);
        emit log_named_uint("credCount after blocked attack", 1);
        emit log_named_uint("shares after later sell", 0);
        emit log_named_uint("credCount after later sell", 0);
    }

    /// Honest buys and sells still maintain the list, including a partial sell and a
    /// swap-and-pop when one of two creds is fully sold. The old public selectors do
    /// not append or strip while that position is open.
    function test_patched_honestBuyAndSellStillWork() public {
        Cred cred = new Cred();
        address user = address(0xA11CE);

        vm.startPrank(user);
        cred.buyShareCred(1, 10);
        cred.buyShareCred(1, 5);
        assertEq(cred.shares(user, 1), 15, "repeat buy adds shares");
        assertEq(cred.credCount(user), 1, "repeat buy does not duplicate the list");
        cred.buyShareCred(2, 4);
        vm.stopPrank();

        assertEq(cred.credCount(user), 2, "second cred registered");
        assertEq(cred.credAt(user, 0), 1, "cred 1 at index 0");
        assertEq(cred.credAt(user, 1), 2, "cred 2 at index 1");

        (bool removed,) = address(cred).call(
            abi.encodeWithSignature("_removeCredIdPerAddress(uint256,address)", uint256(1), user)
        );
        (bool added,) = address(cred).call(
            abi.encodeWithSignature("_addCredIdPerAddress(uint256,address)", uint256(99), user)
        );
        assertFalse(removed, "old remove selector is gone");
        assertFalse(added, "old add selector is gone");
        assertEq(cred.credCount(user), 2, "external calls did not change the list");
        assertEq(cred.shares(user, 1), 15, "shares untouched by the external calls");
        assertEq(cred.credAt(user, 0), 1, "cred 1 still first");

        vm.startPrank(user);
        cred.sellShareCred(1, 3);
        assertEq(cred.shares(user, 1), 12, "partial sell");
        assertEq(cred.credCount(user), 2, "partial sell keeps the list entry");

        cred.sellShareCred(1, 12);
        assertEq(cred.shares(user, 1), 0, "full sell of cred 1");
        assertEq(cred.credCount(user), 1, "only cred 1 removed");
        assertEq(cred.credAt(user, 0), 2, "swap-and-pop left cred 2");
        assertEq(cred.shares(user, 2), 4, "cred 2 balance untouched");

        cred.sellShareCred(2, 4);
        vm.stopPrank();
        assertEq(cred.shares(user, 2), 0, "cred 2 sold");
        assertEq(cred.credCount(user), 0, "list empty");

        emit log_named_uint("cred 1 shares after full sell", 0);
        emit log_named_uint("credCount after both sells", 0);
    }
}

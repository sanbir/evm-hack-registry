// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PodUnwrapLocker.debondAndLock
// rejects a pod whose asset list repeats a token, as Peapods shipped in commit b78912e.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs. PodUnwrapLockerFixed is left unchanged.
import "../patch/src/test/52746-h-1-podunwraplocker-can-be-drained-due-to-an-arbitrary-input.sol";

// Patch verification for finding 52746 (PodUnwrapLocker credits a repeated token twice).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52746-h-1-podunwraplocker-can-be-drained-due-to-an-arbitrary-input_exp.sol.
//
// Run offline: cd 52746-h-1-podunwraplocker-can-be-drained-due-to-an-arbitrary-input_exp && forge test --offline -vv
contract Finding52746PatchTest is Test {
    /// Same Exploit, patched locker: the malicious pod lists peas twice, so
    /// debondAndLock reverts NOD. The honest 100 peas stay, and that lock still pays.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        PodUnwrapLocker locker = e.locker();

        assertEq(token.balanceOf(address(locker)), 100 ether, "setup: honest peas");
        assertEq(token.balanceOf(address(e)), 100 ether, "setup: attacker peas");
        assertEq(locker.currentLockId(), 1, "setup: one honest lock");

        vm.expectRevert(bytes("NOD"));
        e.run();

        assertEq(token.balanceOf(address(locker)), 100 ether, "honest peas stay");
        assertEq(token.balanceOf(address(e)), 100 ether, "attacker keeps their 100");
        assertEq(locker.currentLockId(), 1, "no second lock");
        assertEq(locker.lockAmount(0, 0), 100 ether, "honest lock intact");

        e.victim().take(locker, 0);
        assertEq(token.balanceOf(address(e.victim())), 100 ether, "honest withdraw pays");
        assertEq(token.balanceOf(address(locker)), 0, "locker paid the honest lock");

        console2.log("locker after blocked attack", token.balanceOf(address(locker)));
        console2.log("honest victim after withdraw", token.balanceOf(address(e.victim())));
    }

    /// An honest one-asset pod still locks and withdraws: unique assets pass the
    /// duplicate check, the lock records the 100 received, and withdraw returns them.
    function test_patched_honestDebondAndWithdrawStillWork() public {
        Asset token = new Asset();
        LegitPod legit = new LegitPod(token);
        PodUnwrapLocker locker = new PodUnwrapLocker(address(legit));

        token.mint(address(legit), 100 ether);
        legit.mintShares(address(this), 100 ether);
        legit.approve(address(locker), 100 ether);

        locker.debondAndLock(address(legit), 100 ether);
        assertEq(token.balanceOf(address(locker)), 100 ether, "peas locked");
        assertEq(locker.lockAmount(0, 0), 100 ether, "lock records 100");
        assertEq(locker.currentLockId(), 1, "one lock");

        locker.withdraw(0);
        assertEq(token.balanceOf(address(this)), 100 ether, "withdraw returns 100");
        assertEq(token.balanceOf(address(locker)), 0, "locker empty after honest withdraw");
        assertEq(legit.balanceOf(address(this)), 0, "pod shares spent");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MFD.stake always bounds
// userLocks[onBehalf].length. A constructor maxLocks of 0 is treated as 1, the cap
// the PoC's control already used. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/53446-malicious-user-can-flood-a-user-s-staked-locks-array-and-pre.sol";

// Patch verification for finding 53446 (on-behalf stake floods userLocks until withdraw OOGs).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53446-malicious-user-can-flood-a-user-s-staked-locks-array-and-pre_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53446PatchTest is Test {
    /// Same attack, patched MFD: the first dust stake reverts with "cap", so the
    /// victim's array is never flooded and run() cannot lock the 100 LP.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LP token = e.token();
        MFD mfd = e.mfd();
        Victim victim = e.victim();

        vm.expectRevert(bytes("cap"));
        e.run();

        // The run was rolled back: nothing staked, nothing stuck in MFD.
        assertEq(token.balanceOf(address(victim)), 0, "victim received nothing because nothing was staked");
        assertEq(token.balanceOf(address(mfd)), 0, "MFD holds no LP");
        assertEq(mfd.lockCount(address(victim)), 0, "victim array was not flooded");
        assertEq(mfd.lockCount(address(e)), 0, "attacker array empty");
        console2.log("patched lockCount victim", mfd.lockCount(address(victim)));
        console2.log("patched MFD LP", token.balanceOf(address(mfd)));
    }

    /// Honest flow on the patched MFD deployed the same way as the exploit (maxLocks = 0):
    /// one stake succeeds, a second is rejected, and the expired lock withdraws under the gas cap.
    function test_patched_stakeAndWithdrawStillWork() public {
        LP token = new LP();
        MFD mfd = new MFD(token, 0);
        Victim victim = new Victim();
        token.mint(address(this), 100 ether + 4);
        token.approve(address(mfd), type(uint256).max);

        mfd.stake(address(victim), 100 ether);
        assertEq(mfd.lockCount(address(victim)), 1, "one lock recorded");
        assertEq(token.balanceOf(address(mfd)), 100 ether, "MFD holds the stake");

        vm.expectRevert(bytes("cap"));
        mfd.stake(address(victim), 1);

        victim.pull(address(mfd), 350_000);

        assertEq(token.balanceOf(address(victim)), 100 ether, "victim recovered the stake");
        assertEq(token.balanceOf(address(mfd)), 0, "MFD empty");
        console2.log("honest withdraw victim LP", token.balanceOf(address(victim)));
    }
}

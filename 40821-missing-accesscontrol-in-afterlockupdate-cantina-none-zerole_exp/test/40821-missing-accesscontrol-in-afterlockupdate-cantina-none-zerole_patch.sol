// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): afterLockUpdate carries
// onlyZeroLocker, the check Cantina §3.1.6 recommended (msg.sender == locker).
// Everything else is the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/40821-missing-accesscontrol-in-afterlockupdate-cantina-none-zerole.sol";

// Patch verification for finding 40821 (missing access control on afterLockUpdate).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/40821-missing-accesscontrol-in-afterlockupdate-cantina-none-zerole_exp.sol.
//
// Run offline:
// forge test --offline -vv
contract AfterLockUpdatePatchTest is Test {
    /// Same attack, patched controller: the direct afterLockUpdate reverts, so the
    /// attacker never registers and the 50 RWD emission stays on the controller.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        ZLRewardsController controller = exploit.controller();
        MockToken reward = exploit.rewardToken();
        Attacker attacker = exploit.attacker();

        assertEq(reward.balanceOf(address(controller)), exploit.EMISSION(), "setup: emissions on controller");
        (uint256 beforeAmt,) = controller.userInfo(address(attacker));
        assertEq(beforeAmt, 0, "setup: not registered");

        vm.expectRevert(bytes("Unauthorized: caller is not ZeroLocker"));
        exploit.run();

        (uint256 amt,) = controller.userInfo(address(attacker));
        assertEq(amt, 0, "attacker not registered");
        assertEq(controller.totalRegistered(), 0, "no reward weight");
        assertEq(reward.balanceOf(address(attacker)), 0, "attacker got nothing");
        assertEq(reward.balanceOf(address(controller)), exploit.EMISSION(), "controller keeps 50 RWD");
    }

    /// ZeroLocker can still register a holder's pool balance, and that holder is paid
    /// the full emission. A direct afterLockUpdate from the holder does not.
    function test_patched_lockerRegistersStakeAndUserClaims() public {
        MockToken pool = new MockToken("Pool", "POOL");
        MockToken reward = new MockToken("Reward", "RWD");
        ZeroLocker locker = new ZeroLocker();
        ZLRewardsController controller = new ZLRewardsController(pool, reward, locker);
        locker.setController(controller);

        uint256 stake = 100 ether;
        uint256 emission = 50 ether;
        pool.mint(address(this), stake);
        reward.mint(address(controller), emission);

        vm.expectRevert(bytes("Unauthorized: caller is not ZeroLocker"));
        controller.afterLockUpdate(address(this));
        (uint256 blockedAmt,) = controller.userInfo(address(this));
        assertEq(blockedAmt, 0, "direct call registers nothing");

        locker.notifyLock(address(this));
        (uint256 amt,) = controller.userInfo(address(this));
        assertEq(amt, stake, "locker registered the pool balance");
        assertEq(controller.totalRegistered(), stake, "total weight");

        controller.fundRewards(emission);
        assertEq(controller.pendingReward(address(this)), emission, "full emission");

        uint256 got = controller.claim(address(this));
        assertEq(got, emission, "claim amount");
        assertEq(reward.balanceOf(address(this)), emission, "user paid");
        assertEq(reward.balanceOf(address(controller)), 0, "emissions paid out");
    }
}

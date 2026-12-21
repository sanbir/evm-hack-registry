// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): unstake deducts
// StakingInfo.amount and sets isActive from the remaining balance, the state
// update Sapien shipped in commit f647099. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62035-missing-balance-deduction-in-unstaking-functions-allows-cont.sol";

// Patch verification for finding 62035 (unstake never deducts the staking balance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62035-missing-balance-deduction-in-unstaking-functions-allows-cont_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62035PatchTest is Test {
    /// Same attack, patched staking: the first unstake closes the position, the
    /// second call reverts inactive, and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SapienToken token = e.token();
        SapienStaking staking = e.staking();

        assertEq(token.balanceOf(address(e)), 100e18, "setup: attacker holds the 100 stake");
        assertEq(token.balanceOf(address(staking)), 900e18, "setup: other depositors' 900");

        vm.expectRevert(bytes("inactive"));
        e.run();

        // Harm does not happen: no extra 300 left the pool, the other 900 is intact.
        assertEq(token.balanceOf(address(e)), 100e18, "attacker still holds only the seed");
        assertEq(token.balanceOf(address(staking)), 900e18, "other depositors intact");
        (uint256 still, bool active) = staking.stakes(1);
        assertEq(still, 0, "no live stake recorded");
        assertFalse(active, "position not left active");
    }

    /// An honest staker can still stake and unstake once, and a second unstake
    /// of the same order does not pay again.
    function test_patched_stakeAndUnstakeOnce() public {
        SapienToken token = new SapienToken();
        SapienStaking staking = new SapienStaking(token);
        token.mint(address(staking), 900e18);
        token.mint(address(this), 100e18);
        token.approve(address(staking), 100e18);

        staking.stake(1, 100e18);
        assertEq(token.balanceOf(address(staking)), 1_000e18, "pool after stake");
        (uint256 recorded, bool active) = staking.stakes(1);
        assertEq(recorded, 100e18, "stake recorded");
        assertTrue(active, "stake active");

        staking.unstake(1);
        assertEq(token.balanceOf(address(this)), 100e18, "paid once");
        assertEq(token.balanceOf(address(staking)), 900e18, "others intact");
        (recorded, active) = staking.stakes(1);
        assertEq(recorded, 0, "amount deducted");
        assertFalse(active, "position closed");

        vm.expectRevert(bytes("inactive"));
        staking.unstake(1);
        assertEq(token.balanceOf(address(this)), 100e18, "second unstake pays nothing");
        assertEq(token.balanceOf(address(staking)), 900e18, "pool unchanged after second call");
    }
}

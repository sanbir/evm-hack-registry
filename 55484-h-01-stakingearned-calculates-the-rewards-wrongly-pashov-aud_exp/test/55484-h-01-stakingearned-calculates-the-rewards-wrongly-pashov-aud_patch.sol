// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Staking.earned
// returns 0 while token.balanceOf(address(this)) is below totalStaked, as
// Pashov H-01 recommends. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/55484-h-01-stakingearned-calculates-the-rewards-wrongly-pashov-aud.sol";

// Patch verification for finding 55484 (Staking.earned pays a share of a deficit).
// The control (the deficit still pays 8 on the original code) is the PoC's own test,
// test/55484-h-01-stakingearned-calculates-the-rewards-wrongly-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55484PatchTest is Test {
    address internal constant ALICE = 0x1111111111111111111111111111111111111111;

    /// Same run, patched Staking: earned returns 0 on the deficit, so the exploit's
    /// check that it still earned 8 fails and the 8 FLIP never leaves the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("deficit still earns 8"));
        e.run();

        // run() deploys Token and Staking, so the revert rolls those deploys back.
        // Rebuild the same seed against the patched Staking and show the payout.
        Token token = new Token();
        Staking staking = new Staking(token);
        staking.seed(ALICE, 10 ether, 100 ether, 80 ether);
        assertEq(staking.earned(ALICE), 0, "no reward while underwater");
        assertEq(staking.giveReward(ALICE), 0, "nothing paid");
        assertEq(token.balanceOf(ALICE), 0, "alice received nothing");
        assertEq(token.balanceOf(address(staking)), 80 ether, "80 stays");
        console2.log("patched earned on deficit");
        console2.log(staking.earned(ALICE));
        console2.log("patched pool after giveReward");
        console2.log(token.balanceOf(address(staking)));
    }

    /// Honest distribution still works once the pool is whole: a surplus pays the
    /// staker's share of the profit, and a pool that exactly covers principal pays 0.
    function test_patched_surplusStillPaysReward() public {
        Token token = new Token();
        Staking staking = new Staking(token);
        staking.seed(ALICE, 10 ether, 100 ether, 120 ether);

        // 10 of 100 of 120 = 12; reward is 12 - 10 = 2.
        assertEq(staking.earned(ALICE), 2 ether, "surplus reward");
        assertEq(staking.giveReward(ALICE), 2 ether, "paid 2");
        assertEq(token.balanceOf(ALICE), 2 ether, "alice received 2");
        assertEq(token.balanceOf(address(staking)), 118 ether, "pool left 118");

        Token token2 = new Token();
        Staking staking2 = new Staking(token2);
        staking2.seed(ALICE, 10 ether, 100 ether, 100 ether);
        assertEq(staking2.earned(ALICE), 0, "no profit at par");
        assertEq(staking2.giveReward(ALICE), 0, "nothing paid at par");
        assertEq(token2.balanceOf(address(staking2)), 100 ether, "principal stays");
    }
}

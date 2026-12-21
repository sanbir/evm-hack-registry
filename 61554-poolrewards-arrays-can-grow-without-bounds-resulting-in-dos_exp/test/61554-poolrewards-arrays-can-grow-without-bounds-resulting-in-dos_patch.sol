// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PoolRewards.addReward
// accepts only tokens on allowedRewardToken. The constructor lists the RewardToken
// the pool was given, matching the reward-token allowlist Paladin shipped (Valkyrie
// commit b95ae97). Everything else is byte-for-byte the vulnerable file, including
// PoolRewardsCapped, the Exploit and the run it performs.
import "../patch/src/test/61554-poolrewards-arrays-can-grow-without-bounds-resulting-in-dos.sol";

// Patch verification for finding 61554 (uncapped poolRewards array).
// The control (six spam rewards make claim revert and 1,000 RWD stay in the pool
// on the original code) is the PoC's own test,
// test/61554-poolrewards-arrays-can-grow-without-bounds-resulting-in-dos_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61554PatchTest is Test {
    /// Same run, patched pool: the first spam addReward reverts, so the seven-entry
    /// loop never forms and the 1,000 RWD are not left stuck behind a failed claim.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PoolRewards pool = e.pool();
        RewardToken token = e.token();

        vm.expectRevert(abi.encodeWithSelector(PoolRewards.RewardTokenNotAllowed.selector, address(uint160(1))));
        e.run();

        // The run was rolled back: nothing registered, nothing funded, LP unpaid.
        assertEq(pool.rewardCount(), 0, "no reward entries after the rollback");
        assertEq(token.balanceOf(address(pool)), 0, "pool holds nothing after the rollback");
        assertEq(token.balanceOf(LP), 0, "LP untouched by the rolled-back run");
        assertEq(token.balanceOf(address(e)), 1000 ether, "exploit still holds the minted rewards");

        // The same steps the run performs, on the same patched pool: list the real
        // token, fund 1,000 RWD, reject a spam address, then claim for the LP.
        vm.startPrank(address(e));
        pool.addReward(address(token));
        token.transfer(address(pool), 1000 ether);
        vm.stopPrank();
        vm.expectRevert(abi.encodeWithSelector(PoolRewards.RewardTokenNotAllowed.selector, address(uint160(1))));
        pool.addReward(address(uint160(1)));
        assertEq(pool.rewardCount(), 1, "only the listed token is registered");

        uint256 paid = pool.claim(LP);
        assertEq(paid, 1000 ether, "claim pays 1000 RWD");
        assertEq(token.balanceOf(LP), 1000 ether, "LP received the rewards");
        assertEq(token.balanceOf(address(pool)), 0, "pool was emptied");
        console2.log("patched: rewardCount", pool.rewardCount());
        console2.log("patched: LP received", token.balanceOf(LP));
        console2.log("patched: pool left", token.balanceOf(address(pool)));
    }

    /// The patched pool still pays an honest LP: the listed token can be registered,
    /// a second add of the same token is a no-op, an unlisted address is rejected,
    /// and claim transfers the 1,000 RWD.
    function test_patched_listedTokenStillPaysClaim() public {
        RewardToken token = new RewardToken();
        PoolRewards pool = new PoolRewards(token);
        token.mint(address(this), 1000 ether);

        assertTrue(pool.allowedRewardToken(address(token)), "constructor listed the pool token");
        pool.addReward(address(token));
        pool.addReward(address(token));
        assertEq(pool.rewardCount(), 1, "duplicate listing stays one entry");

        vm.expectRevert(abi.encodeWithSelector(PoolRewards.RewardTokenNotAllowed.selector, address(uint160(1))));
        pool.addReward(address(uint160(1)));
        assertEq(pool.rewardCount(), 1, "spam address was not pushed");

        token.transfer(address(pool), 1000 ether);
        uint256 paid = pool.claim(LP);
        assertEq(paid, 1000 ether, "listed token pays 1000 RWD");
        assertEq(token.balanceOf(LP), 1000 ether, "LP received the rewards");
        assertEq(token.balanceOf(address(pool)), 0, "pool emptied");
        assertEq(pool.rewardPerToken(address(token)), 1, "listed token state updated");
    }
}

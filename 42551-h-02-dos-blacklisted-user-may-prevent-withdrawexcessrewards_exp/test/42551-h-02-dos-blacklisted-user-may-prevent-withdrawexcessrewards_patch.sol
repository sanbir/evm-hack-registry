// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): withdraw() credits a
// failed payout instead of reverting, so a blacklisted depositor can still close
// the receipt and totalDepositsWei can reach 0. Everything else is the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards.sol";

// Patch verification for finding 42551 (blacklisted user blocks withdrawExcessRewards).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/42551-h-02-dos-blacklisted-user-may-prevent-withdrawexcessrewards_exp.sol.
//
// Run offline: forge test --offline -vv
contract FactoryDaoH02PatchTest is Test {
    uint256 constant HONEST_DEP = 50 ether;
    uint256 constant ATTACKER_DEP = 1;
    uint256 constant REWARD_FUND = 100 ether;
    uint256 constant HONEST_REWARD = 99999999999999999998;
    uint256 constant ATTACKER_REWARD = 2;

    /// Same attack, patched factory: the blacklisted withdraw succeeds, so the
    /// exploit's require that it must fail reverts and excess rewards are not locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PermissionlessBasicPoolFactory factory = e.factory();
        MockERC20 rewardTok = e.rewardTok();
        MockERC20 depositTok = e.depositTok();

        vm.expectRevert(bytes("attacker withdraw must fail"));
        e.run();

        // run() rolled back: constructor deposits and reward funding are intact.
        assertEq(factory.totalDeposits(e.poolId()), HONEST_DEP + ATTACKER_DEP, "setup deposits");
        assertEq(factory.rewardFundingOf(e.poolId(), 0), REWARD_FUND, "setup funding");
        assertEq(rewardTok.balanceOf(address(factory)), REWARD_FUND, "setup rewards held");

        // Replay the same steps without the exploit's buggy requires.
        rewardTok.setBlacklist(address(e.attacker()), true);
        e.honest().withdraw(factory, 0);
        assertEq(factory.totalDeposits(e.poolId()), ATTACKER_DEP, "honest exited");
        assertEq(rewardTok.balanceOf(address(e.honest())), HONEST_REWARD, "honest rewards paid");
        assertEq(depositTok.balanceOf(address(e.honest())), HONEST_DEP, "honest deposit returned");

        e.attacker().withdraw(factory, 1);
        assertEq(factory.totalDeposits(e.poolId()), 0, "blacklisted receipt closed");
        assertEq(depositTok.balanceOf(address(e.attacker())), ATTACKER_DEP, "attacker deposit returned");
        assertEq(factory.claimable(address(e.attacker()), address(rewardTok)), ATTACKER_REWARD, "rewards credited");
        assertEq(rewardTok.balanceOf(address(e.attacker())), 0, "blacklist still blocks the push");

        uint256 poolId = e.poolId();
        vm.prank(address(e));
        factory.withdrawExcessRewards(poolId);
        assertEq(factory.rewardFundingOf(e.poolId(), 0), 0, "no leftover funding");
        // Remaining funding was 0 after both cash-outs; credited rewards stay until claim.
        assertEq(rewardTok.balanceOf(address(factory)), ATTACKER_REWARD, "credited rewards stay until claim");
    }

    /// Honest users still deposit and withdraw, and a later claim pays a credited amount.
    function test_patched_honestWithdrawAndClaimStillWork() public {
        MockERC20 dep = new MockERC20("Deposit", "DEP");
        MockERC20 rwd = new MockERC20("Reward", "RWD");
        PermissionlessBasicPoolFactory factory = new PermissionlessBasicPoolFactory();
        User honest = new User();
        User stuck = new User();

        address[] memory rts = new address[](1);
        rts[0] = address(rwd);
        uint256 poolId = factory.createPool(address(dep), rts, 0);

        rwd.mint(address(this), REWARD_FUND);
        rwd.approve(address(factory), REWARD_FUND);
        factory.fundRewards(poolId, 0, REWARD_FUND);

        dep.mint(address(honest), HONEST_DEP);
        dep.mint(address(stuck), ATTACKER_DEP);
        honest.approve(dep, address(factory), HONEST_DEP);
        stuck.approve(dep, address(factory), ATTACKER_DEP);
        honest.deposit(factory, poolId, HONEST_DEP);
        stuck.deposit(factory, poolId, ATTACKER_DEP);

        honest.withdraw(factory, 0);
        assertEq(rwd.balanceOf(address(honest)), HONEST_REWARD, "honest rewards");
        assertEq(dep.balanceOf(address(honest)), HONEST_DEP, "honest deposit");
        assertEq(factory.totalDeposits(poolId), ATTACKER_DEP, "stuck deposit remains");

        rwd.setBlacklist(address(stuck), true);
        stuck.withdraw(factory, 1);
        assertEq(factory.totalDeposits(poolId), 0, "pool emptied");
        assertEq(dep.balanceOf(address(stuck)), ATTACKER_DEP, "deposit returned");
        assertEq(factory.claimable(address(stuck), address(rwd)), ATTACKER_REWARD, "credited");

        factory.withdrawExcessRewards(poolId);
        assertEq(factory.rewardFundingOf(poolId, 0), 0, "excess path open");
        assertEq(rwd.balanceOf(address(this)), 0, "no excess left after both cash-outs");

        rwd.setBlacklist(address(stuck), false);
        vm.prank(address(stuck));
        factory.claim(address(rwd));
        assertEq(rwd.balanceOf(address(stuck)), ATTACKER_REWARD, "claim paid");
        assertEq(factory.claimable(address(stuck), address(rwd)), 0, "claim cleared");
        assertEq(rwd.balanceOf(address(factory)), 0, "factory reward balance cleared");
    }
}

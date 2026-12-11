// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in BobStaking.instantWithdraw,
// the delegated branch also pulls _amountForContract (the early-withdraw penalty) from the
// surrogate into BobStaking, as Pashov's recommendation for C-01 asks. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/63717-c-01-instantwithdraw-does-not-transfer-amountforcontract-lo.sol";

// Patch verification for finding 63717 (BOB Staking C-01: instantWithdraw leaves the
// penalty in the DelegationSurrogate). The control (the penalty is stuck on the original
// code) is the PoC's own test,
// test/63717-c-01-instantwithdraw-does-not-transfer-amountforcontract-lo_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding63717PatchTest is Test {
    address internal constant DELEGATEE = address(0xD1);

    /// Same run, patched BobStaking: the penalty reaches the staking contract, so the
    /// exploit's check that 0.5 BOB is stuck in the surrogate fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        BobStaking staking = e.staking();

        vm.expectRevert(bytes("penalty stuck in surrogate"));
        e.run();

        // The run was rolled back as a whole.
        assertEq(address(staking.storedSurrogates(DELEGATEE)), address(0), "no surrogate left behind");
        assertEq(staking.rewardTokenBalance(), 0, "no paper reward");

        // The same steps, run directly against the patched contract: nothing stays in the
        // surrogate and the penalty the contract books is the penalty it actually holds.
        token.mint(address(staking), 1000e18);
        token.mint(address(this), 1e18);
        token.approve(address(staking), type(uint256).max);
        staking.stake(1e18, address(this), 0);
        staking.setWhitelistedDelegatee(DELEGATEE, true);
        staking.alterGovernanceDelegatee(DELEGATEE);
        DelegationSurrogate surrogate = staking.storedSurrogates(DELEGATEE);
        assertEq(token.balanceOf(address(surrogate)), 1e18, "stake sits in the surrogate");

        uint256 contractBefore = token.balanceOf(address(staking));
        staking.instantWithdraw(address(this));
        uint256 contractAfter = token.balanceOf(address(staking));

        assertEq(token.balanceOf(address(surrogate)), 0, "nothing stuck in the surrogate");
        assertEq(contractAfter - contractBefore, 0.5e18, "penalty reached BobStaking");
        assertEq(staking.rewardTokenBalance(), contractAfter - contractBefore, "booked == received");
        assertEq(token.balanceOf(address(this)), 0.5e18, "user gets its 50%");
        console2.log("surrogate balance after withdraw", token.balanceOf(address(surrogate)));
        console2.log("penalty received by BobStaking", contractAfter - contractBefore);
    }

    /// Honest flows still work: a delegated staker (also after switching delegatees) and a
    /// non-delegated staker both get 50%, and every penalty ends up in BobStaking, so the
    /// contract's token balance always covers stakingTokenBalance + rewardTokenBalance.
    function test_patched_instantWithdrawPaysUserAndBooksPenalty() public {
        MockERC20 token = new MockERC20("BOB", "BOB");
        BobStaking staking = new BobStaking(token);
        staking.setWhitelistedDelegatee(DELEGATEE, true);
        staking.setWhitelistedDelegatee(address(0xD2), true);

        address alice = address(0xA11CE); // delegated, then re-delegated
        address bob = address(0xB0B); // never delegated
        _fundAndStake(token, staking, alice, 4e18);
        _fundAndStake(token, staking, bob, 2e18);

        vm.startPrank(alice);
        staking.alterGovernanceDelegatee(DELEGATEE);
        staking.alterGovernanceDelegatee(address(0xD2));
        vm.stopPrank();
        DelegationSurrogate s1 = staking.storedSurrogates(DELEGATEE);
        DelegationSurrogate s2 = staking.storedSurrogates(address(0xD2));
        assertEq(token.balanceOf(address(s1)), 0, "moved out of the first surrogate");
        assertEq(token.balanceOf(address(s2)), 4e18, "stake in the second surrogate");

        vm.prank(alice);
        staking.instantWithdraw(alice);
        assertEq(token.balanceOf(alice), 2e18, "alice gets 50%");
        assertEq(token.balanceOf(address(s2)), 0, "surrogate emptied");
        (uint256 aliceStake,,,) = staking.stakers(alice);
        assertEq(aliceStake, 0, "alice's stake cleared");

        vm.prank(bob);
        staking.instantWithdraw(address(0xBEEF));
        assertEq(token.balanceOf(address(0xBEEF)), 1e18, "bob's receiver gets 50%");

        assertEq(staking.rewardTokenBalance(), 3e18, "2 + 1 penalty booked");
        assertEq(staking.stakingTokenBalance(), 0, "no stake left");
        assertEq(token.balanceOf(address(staking)), 3e18, "both penalties held by BobStaking");
        assertEq(
            token.balanceOf(address(staking)),
            staking.stakingTokenBalance() + staking.rewardTokenBalance(),
            "balance covers the books"
        );
    }

    function _fundAndStake(MockERC20 token, BobStaking staking, address who, uint256 amt) internal {
        token.mint(who, amt);
        vm.startPrank(who);
        token.approve(address(staking), type(uint256).max);
        staking.stake(amt, who, 0);
        vm.stopPrank();
    }
}

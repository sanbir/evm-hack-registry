// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BobStaking.alterGovernanceDelegatee
// reverts with "ZeroDelegatee" when newDelegatee == address(0), the fix Pashov recommended for
// H-02 ("disable delegating to address(0)"). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/63720-h-02-delegating-to-address0-empties-contract-via-altergovern.sol";

// Patch verification for finding 63720 (BOB Staking H-02).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63720-h-02-delegating-to-address0-empties-contract-via-altergovern_exp.sol.
//
// Run offline: forge test --offline -vv
contract BobDelegateZeroPatchTest is Test {
    address constant DELEGATEE = address(0xD1);
    address constant DELEGATEE_2 = address(0xD2);

    /// Same attack, patched staking: the Exploit's delegate-to-address(0) step reverts, so
    /// run() reverts as a whole.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 token = exploit.token();
        BobStaking staking = exploit.staking();

        vm.expectRevert(bytes("ZeroDelegatee"));
        exploit.run();

        assertEq(exploit.drained(), 0, "nothing drained");
        assertEq(token.balanceOf(address(staking)), 0, "run rolled back");
    }

    /// The same D1 -> 0 -> D1 cycle replayed step by step against a funded patched contract:
    /// the stake moves to the D1 surrogate once, the zero step reverts, and the 1000e18
    /// rewards never leave the staking contract.
    function test_patched_rewardsStayAfterCycleAttempt() public {
        MockERC20 token = new MockERC20("BOB", "BOB");
        BobStaking staking = new BobStaking(token);
        token.mint(address(this), 1001e18);
        token.approve(address(staking), type(uint256).max);
        staking.depositRewardTokens(1000e18);
        staking.stake(1e18, address(this), 0);
        staking.setWhitelistedDelegatee(DELEGATEE, true);
        assertEq(token.balanceOf(address(staking)), 1001e18, "rewards + stake");

        staking.alterGovernanceDelegatee(DELEGATEE);
        assertEq(token.balanceOf(address(staking)), 1000e18, "stake moved to the surrogate");

        vm.expectRevert(bytes("ZeroDelegatee"));
        staking.alterGovernanceDelegatee(address(0));

        // The re-delegate step of the attack is now a no-op request and reverts too.
        vm.expectRevert(bytes("DelegateeUnchanged"));
        staking.alterGovernanceDelegatee(DELEGATEE);

        assertEq(token.balanceOf(address(staking)), 1000e18, "rewards intact");
        assertEq(token.balanceOf(address(staking.storedSurrogates(DELEGATEE))), 1e18, "only own stake delegated");
        assertEq(address(staking.storedSurrogates(address(0))), address(0), "no zero surrogate deployed");
    }

    /// Honest delegation still works: first delegation pulls the stake from the contract,
    /// switching delegatees moves it between surrogates, and switching back works.
    function test_patched_delegationSwitchesStillWork() public {
        MockERC20 token = new MockERC20("BOB", "BOB");
        BobStaking staking = new BobStaking(token);
        token.mint(address(this), 1005e18);
        token.approve(address(staking), type(uint256).max);
        staking.depositRewardTokens(1000e18);
        staking.stake(5e18, address(this), 0);

        staking.alterGovernanceDelegatee(DELEGATEE);
        DelegationSurrogate s1 = staking.storedSurrogates(DELEGATEE);
        assertEq(token.balanceOf(address(s1)), 5e18, "first delegation");
        assertEq(token.balanceOf(address(staking)), 1000e18, "rewards untouched");

        staking.alterGovernanceDelegatee(DELEGATEE_2);
        DelegationSurrogate s2 = staking.storedSurrogates(DELEGATEE_2);
        assertEq(token.balanceOf(address(s1)), 0, "moved out of D1");
        assertEq(token.balanceOf(address(s2)), 5e18, "moved into D2");

        staking.alterGovernanceDelegatee(DELEGATEE);
        assertEq(token.balanceOf(address(s1)), 5e18, "back in D1");
        assertEq(token.balanceOf(address(s2)), 0, "D2 empty");
        assertEq(token.balanceOf(address(staking)), 1000e18, "rewards still untouched");
        (uint256 amount, address delegatee) = staking.stakers(address(this));
        assertEq(amount, 5e18, "stake recorded");
        assertEq(delegatee, DELEGATEE, "delegatee recorded");
    }
}

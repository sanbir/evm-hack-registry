// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StakingKo.deligateStake pulls
// the tokens from msg.sender instead of the caller-supplied _account, as Shieldify's H-01
// recommendation asks. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/49513-h-01-attacker-can-redirect-funds-to-staking-via-allowances-s.sol";

// Patch verification for finding 49513 (StakingKo.deligateStake spends another account's allowance).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/49513-h-01-attacker-can-redirect-funds-to-staking-via-allowances-s_exp.sol.
//
// Run offline: forge test --offline -vv
contract AllowanceRedirectPatchTest is Test {
    uint256 internal constant AMOUNT = 1000 ether;

    /// Same attack, patched StakingKo: deligateStake(victim, ..., 1000) now pulls from the
    /// attacker, who holds no KO and gave no allowance, so the transfer reverts and the
    /// victim's 2000 KO and its open 1000 allowance stay untouched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        StakingKo staking = e.staking();
        Holder victim = e.victim();

        vm.expectRevert(bytes("from"));
        e.run();

        assertEq(token.balanceOf(address(staking)), 0, "staking received nothing");
        assertEq(staking.staked(0, address(victim)), 0, "no stake forced on the victim");

        // Rebuild the exact pre-attack state (victim holds 2000, approved StakingKo for 1000)
        // and replay the attacker's call outside run(), so the victim's state can be checked.
        token.mint(address(victim), AMOUNT * 2);
        victim.approveSpender(address(token), address(staking), AMOUNT);
        address attacker = makeAddr("attacker");

        vm.prank(attacker);
        vm.expectRevert(bytes("from"));
        staking.deligateStake(address(victim), 0, 0, AMOUNT, 0, 0, "");

        assertEq(token.balanceOf(address(victim)), AMOUNT * 2, "victim keeps 2000");
        assertEq(token.allowance(address(victim), address(staking)), AMOUNT, "allowance not spent");
        assertEq(token.balanceOf(address(staking)), 0, "staking still empty");
        assertEq(staking.staked(0, address(victim)), 0, "victim has no stake");
    }

    /// The patched deligateStake still works: a user stakes for itself, and a delegator stakes
    /// on behalf of a beneficiary with its own tokens (the beneficiary's balance is untouched).
    function test_patched_selfAndDelegatedStakeStillWork() public {
        MockToken token = new MockToken();
        StakingKo staking = new StakingKo(address(token));
        address beneficiary = makeAddr("beneficiary");
        token.mint(beneficiary, AMOUNT);

        token.mint(address(this), AMOUNT * 3);
        token.approve(address(staking), AMOUNT * 3);

        staking.deligateStake(address(this), 0, 0, AMOUNT, 0, 0, "");
        assertEq(staking.staked(0, address(this)), AMOUNT, "self stake credited");
        assertEq(token.balanceOf(address(this)), AMOUNT * 2, "self stake paid by caller");

        staking.deligateStake(beneficiary, 0, 0, AMOUNT * 2, 0, 0, "");
        assertEq(staking.staked(0, beneficiary), AMOUNT * 2, "delegated stake credited to beneficiary");
        assertEq(token.balanceOf(address(this)), 0, "delegator paid");
        assertEq(token.balanceOf(beneficiary), AMOUNT, "beneficiary's own KO untouched");
        assertEq(token.balanceOf(address(staking)), AMOUNT * 3, "staking holds both stakes");

        vm.expectRevert(bytes("amount = 0"));
        staking.deligateStake(beneficiary, 0, 0, 0, 0, 0, "");
    }
}

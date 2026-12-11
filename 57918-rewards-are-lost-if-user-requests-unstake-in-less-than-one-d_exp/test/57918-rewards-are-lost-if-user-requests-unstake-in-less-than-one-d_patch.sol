// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// DIAWhitelistedStaking.getRewardForStakingStore accrues by the second,
// rate * passedSeconds * principal / (1 days * 10000), instead of flooring the
// window to whole days. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/57918-rewards-are-lost-if-user-requests-unstake-in-less-than-one-d.sol";

// Patch verification for finding 57918 (MixBytes, DIA Lumina Staking, High 1).
// The control (the 12-hour window pays 0 on the original code) is the PoC's own test,
// test/57918-rewards-are-lost-if-user-requests-unstake-in-less-than-one-d_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57918PatchTest is Test {
    uint256 constant PRINCIPAL = 10_000 ether;
    uint256 constant RATE = 100; // bps per day

    // DIAWhitelistedStaking storage: rewardRatePerDay (0), STAKING_TOKEN (1), stakingStores (2).
    // Each StakingStore is 2 slots: principal, then stakingStartTime | unstakingRequestTime << 64.
    uint256 constant STORES_SLOT = 2;

    /// Same run, patched staking: the 12-hour window quotes 50 WDIA, unstake pays the 50 to
    /// the staker, and the run's own check that the quote is 0 reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakeToken token = e.token();
        DIAWhitelistedStaking staking = e.staking();

        vm.expectRevert(bytes("12 hours quotes 0"));
        e.run();

        // Rolled back: no stake left behind, no reward stranded in the contract.
        assertEq(token.balanceOf(address(staking)), 0, "no WDIA stranded in staking");
        assertEq(token.balanceOf(address(e)), 50 ether, "staker still holds the 50 WDIA");
        assertEq(e.kept(), 0, "kept never recorded");

        // The same steps without the run's final checks: the half day is paid, nothing stays.
        uint256 index = staking.openStake(PRINCIPAL);
        assertEq(staking.getRewardForStakingStore(index), 50 ether, "12 hours quotes 50");
        token.mint(address(staking), 50 ether);
        uint256 paid = staking.unstake(index);
        assertEq(paid, 50 ether, "unstake pays the half day");
        assertEq(token.balanceOf(address(this)), 50 ether, "staker received 50 WDIA");
        assertEq(token.balanceOf(address(staking)), 0, "nothing left in the contract");
    }

    /// Whole days pay exactly what the original formula paid; partial days are pro rata.
    function test_patched_wholeDaysUnchangedAndPartialDaysPaid() public {
        StakeToken token = new StakeToken();
        DIAWhitelistedStaking staking = new DIAWhitelistedStaking(token, RATE);
        uint256 index = staking.openStake(PRINCIPAL);

        // One full day: 100 WDIA, as before the fix.
        _setWindow(staking, index, 1, 1 + 1 days);
        assertEq(staking.getRewardForStakingStore(index), 100 ether, "1 day = 100");
        // Two full days: 200 WDIA, as before the fix.
        _setWindow(staking, index, 1, 1 + 2 days);
        assertEq(staking.getRewardForStakingStore(index), 200 ether, "2 days = 200");
        // 1.5 days: 150 WDIA (the original paid 100).
        _setWindow(staking, index, 1, 1 + 1 days + 12 hours);
        assertEq(staking.getRewardForStakingStore(index), 150 ether, "1.5 days = 150");
        // 6 hours: 25 WDIA (the original paid 0).
        _setWindow(staking, index, 1, 1 + 6 hours);
        assertEq(staking.getRewardForStakingStore(index), 25 ether, "6 hours = 25");
        // Zero-length window: 0.
        _setWindow(staking, index, 1, 1);
        assertEq(staking.getRewardForStakingStore(index), 0, "0 seconds = 0");

        // An honest unstake of a 1.5-day stake pays 150 from a funded contract.
        _setWindow(staking, index, 1, 1 + 1 days + 12 hours);
        token.mint(address(staking), 150 ether);
        assertEq(staking.unstake(index), 150 ether, "unstake returns 150");
        assertEq(token.balanceOf(address(this)), 150 ether, "staker received 150");
        assertEq(token.balanceOf(address(staking)), 0, "contract paid out exactly the reward");
    }

    function _setWindow(DIAWhitelistedStaking staking, uint256 index, uint64 start, uint64 request) internal {
        bytes32 slot = bytes32(uint256(keccak256(abi.encode(STORES_SLOT))) + index * 2 + 1);
        vm.store(address(staking), slot, bytes32(uint256(start) | (uint256(request) << 64)));
        (uint256 principal, uint64 s, uint64 r) = staking.stakingStores(index);
        assertEq(principal, PRINCIPAL, "principal untouched");
        assertEq(s, start, "start set");
        assertEq(r, request, "request set");
    }
}

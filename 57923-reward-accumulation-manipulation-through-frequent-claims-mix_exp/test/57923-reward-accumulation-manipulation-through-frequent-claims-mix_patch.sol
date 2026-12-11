// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Staking._updateRewardAccumulator()
// advances rewardLastUpdateTime by the whole days it paid (DIA's shipped fix,
// `rewardLastUpdateTime += SECONDS_IN_A_DAY * daysElapsed`) instead of jumping it to
// block.timestamp. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {
    Exploit,
    Staking,
    MockToken
} from "../patch/src/test/57923-reward-accumulation-manipulation-through-frequent-claims-mix.sol";
// The ORIGINAL contracts, under aliases, for the control.
import {
    Exploit as VulnExploit,
    Staking as VulnStaking,
    MockToken as VulnMockToken
} from "./57923-reward-accumulation-manipulation-through-frequent-claims-mix.sol";

// Patch verification for finding 57923 (DIA Lumina: a claim floors the partial day and moves
// the reward clock to now, so the dropped fraction never accrues).
// The PoC's own test (test/57923-..._exp.sol) is also a control and must still pass.
//
// Run offline: forge test --offline -vv
contract FrequentClaimPatchTest is Test {
    uint256 internal constant WHEN = 1_700_000_000;
    uint256 internal constant GAP = 1 days + 12 hours;

    /// Control, original code: after the attack the clock sits at `now`, so the 12 hours the
    /// floor dropped are gone. Half a day later the next claim still sees a 12 hour gap and
    /// pays 0: two full days of staking have paid 100 instead of 200.
    function test_vulnerable_halfDayIsNeverPaid() public {
        vm.warp(WHEN);
        VulnExploit e = new VulnExploit();
        e.run();
        VulnStaking staking = e.staking();
        VulnMockToken token = e.token();
        assertEq(e.firstPaid(), 100 ether, "first claim paid one floored day");
        assertEq(staking.rewardLastUpdateTime(), WHEN, "clock jumped to now: the 12h remainder is dropped");

        token.mint(address(staking), 100 ether); // fund the second day
        vm.warp(WHEN + 12 hours); // two full days since the stake was opened
        uint256 paid = staking.claim(address(e));
        assertEq(paid, 0, "the dropped half day never comes back");
        assertEq(staking.fairReward(), 200 ether, "fair accrual for 2 days");
        assertEq(token.balanceOf(address(e)), 100 ether, "staker holds 100 of the fair 200");
    }

    /// Same attack, patched code. run() still completes (its asserts only check what is paid at
    /// this one timestamp: 100 for the one completed day, 0 for the immediate second claim), but
    /// the clock now stops at `lastUpdate + 1 day`, so the remaining 12 hours stay in the gap.
    /// Half a day later the second full day pays 100: nothing was burned.
    function test_patched_exploitBlocked() public {
        vm.warp(WHEN);
        Exploit e = new Exploit();
        e.run();
        Staking staking = e.staking();
        MockToken token = e.token();
        assertEq(e.firstPaid(), 100 ether, "first claim pays the one full day");
        assertEq(e.secondPaid(), 0, "immediate second claim: no new full day yet");
        assertEq(staking.rewardLastUpdateTime(), WHEN - 12 hours, "clock kept the 12h remainder");
        assertEq(token.balanceOf(address(staking)), 50 ether, "the 50 for the half day is still in the contract");

        token.mint(address(staking), 100 ether); // fund the second day
        vm.warp(WHEN + 12 hours); // two full days since the stake was opened
        uint256 paid = staking.claim(address(e));
        assertEq(paid, 100 ether, "the second full day is paid, including the kept 12h");
        assertEq(staking.rewardLastUpdateTime(), WHEN + 12 hours, "clock caught up with whole days");
        assertEq(token.balanceOf(address(e)), staking.fairReward(), "staker holds the fair 200");
        assertEq(token.balanceOf(address(e)), 200 ether, "200 for 2 days");
    }

    /// Functionality + the finding's griefing scenario: claims every 13 hours (each gap shorter
    /// than a day) no longer freeze the accumulator. Over 4 days and 8 claims the staker is paid
    /// exactly 4 full days, the same as one claim per day.
    function test_patched_frequentClaimsStillPayEveryFullDay() public {
        vm.warp(WHEN);
        MockToken token = new MockToken();
        Staking staking = new Staking(address(token));
        token.mint(address(staking), 1_000 ether);
        address user = address(0xBEEF);
        staking.open(user, WHEN);

        for (uint256 i = 1; i <= 8; i++) {
            vm.warp(WHEN + i * 13 hours);
            staking.claim(user);
        }
        // 104 hours = 4 days 8 hours: 4 full days paid, the 8 hours wait in the gap.
        assertEq(token.balanceOf(user), 400 ether, "4 full days paid despite sub-day claims");
        assertEq(staking.rewardLastUpdateTime(), WHEN + 4 days, "clock on the last whole day");

        vm.warp(WHEN + 5 days);
        staking.claim(user);
        assertEq(token.balanceOf(user), 500 ether, "fifth day paid once it completes");
        assertEq(token.balanceOf(user), staking.fairReward(), "matches the fair accrual on a whole day");
    }

    /// Control for the griefing scenario on the original code: the same 13 hour claims pay 0.
    function test_vulnerable_frequentClaimsFreezeRewards() public {
        vm.warp(WHEN);
        VulnMockToken token = new VulnMockToken();
        VulnStaking staking = new VulnStaking(address(token));
        token.mint(address(staking), 1_000 ether);
        address user = address(0xBEEF);
        staking.open(user, WHEN);

        for (uint256 i = 1; i <= 8; i++) {
            vm.warp(WHEN + i * 13 hours);
            staking.claim(user);
        }
        assertEq(token.balanceOf(user), 0, "every claim floored to 0 days and moved the clock");
    }
}

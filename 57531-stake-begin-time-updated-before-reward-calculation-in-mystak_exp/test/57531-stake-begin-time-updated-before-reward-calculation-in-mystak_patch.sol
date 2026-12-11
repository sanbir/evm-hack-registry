// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MyStaking.stake reads
// getDivisorByTime(stakeBegin[msg.sender]) before setTimer resets stakeBegin, as Zokyo's
// recommendation asks ("update stakeBegin after rewards are calculated"). Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57531-stake-begin-time-updated-before-reward-calculation-in-mystak.sol";

// Patch verification for finding 57531 (MyStaking.stake resets the timer before pricing the fee).
// The control (the max fee is charged on the original code) is the PoC's own test,
// test/57531-stake-begin-time-updated-before-reward-calculation-in-mystak_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57531PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant TS = 31_536_001; // one year after the seeded stakeBegin of 1

    function setUp() public {
        vm.warp(TS);
    }

    /// Same run, patched staking: the year-old stake is charged the 10 MYR long-stake fee,
    /// so the exploit's check that the 100 MYR maximum fee was taken fails and the run is
    /// rolled back. Re-running the same stake shows the fair split.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken reward = e.reward();
        MyStaking staking = e.staking();

        vm.expectRevert(bytes("max fee"));
        e.run();

        // The run was rolled back: no fee reached the sink, nothing was paid out.
        assertEq(reward.balanceOf(SINK), 0, "no fee taken");
        assertEq(reward.balanceOf(address(e)), 0, "no payout");
        assertEq(staking.lastFee(), 0, "no fee recorded");

        // The same state the exploit builds (1,000 MYR pending, stakeBegin 1, one year later)
        // is now charged the long-stake fee.
        reward.mint(address(staking), 1000 ether);
        staking.seed(address(this), 1000 ether);
        staking.stake(0);
        assertEq(staking.lastFee(), 10 ether, "long-stake fee, divisor 100");
        assertEq(staking.lastNet(), 990 ether, "staker keeps the fee advantage");
        assertEq(reward.balanceOf(SINK), 10 ether, "sink gets 10, not 100");
        assertEq(reward.balanceOf(address(this)), 990 ether, "staker gets 990, not 900");
        console2.log("patched fee (MYR wei)");
        console2.log(staking.lastFee());
    }

    /// The patched stake still prices short stakes at the maximum fee, and still resets
    /// the timer: the next stake after a reset is a fresh, short stake.
    function test_patched_feeFollowsStakeAgeAndTimerResets() public {
        MiniToken reward = new MiniToken("MY Reward", "MYR");
        MyStaking staking = new MyStaking(reward, SINK);
        reward.mint(address(staking), 2000 ether);

        // Long stake (begin 1, now one year later): divisor 100, 10 MYR fee.
        staking.seed(address(this), 1000 ether);
        staking.stake(0);
        assertEq(staking.lastFee(), 10 ether, "long stake: 1% fee");
        assertEq(staking.lastNet(), 990 ether, "long stake net");
        assertEq(staking.stakeBegin(address(this)), TS, "timer reset after pricing");
        assertEq(staking.unclaimedAmount(address(this)), 1000 ether, "gross booked");

        // A stake that began only 30 days ago pays the maximum 10% fee.
        address user = address(0xBEEF);
        staking.seed(user, 1000 ether);
        vm.store(address(staking), keccak256(abi.encode(user, uint256(0))), bytes32(TS - 30 days));
        assertEq(staking.stakeBegin(user), TS - 30 days, "short stake begin");
        vm.prank(user);
        staking.stake(0);
        assertEq(staking.lastFee(), 100 ether, "short stake: 10% fee");
        assertEq(staking.lastNet(), 900 ether, "short stake net");
        assertEq(reward.balanceOf(user), 900 ether, "short staker paid");
        assertEq(staking.stakeBegin(user), TS, "timer reset");
        assertEq(reward.balanceOf(SINK), 110 ether, "fees: 10 + 100");
    }
}

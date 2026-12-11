// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MyStaking.claimableAmount
// takes FEE_BPS of pending[user] only, not of unclaimedAmount[user], which is already
// stored net of fee (Zokyo's recommendation). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the claim it performs.
import "../patch/src/test/57534-fee-can-be-applied-multiple-times-to-same-rewards-in-mystaki.sol";

// Patch verification for finding 57534 (MyStaking charges the fee again on net unclaimed rewards).
// The control (the second fee is taken on the original code) is the PoC's own test,
// test/57534-fee-can-be-applied-multiple-times-to-same-rewards-in-mystaki_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57534PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    // MyStaking storage: slot 0 unclaimedAmount, slot 1 pending (FEE_BPS is a constant,
    // reward and feeTo are immutables).
    uint256 internal constant PENDING_SLOT = 1;

    function _setPending(MyStaking staking, address user, uint256 amount) internal {
        vm.store(address(staking), keccak256(abi.encode(user, PENDING_SLOT)), bytes32(amount));
    }

    /// Same claim, patched MyStaking: the 1,000 RWD stored net of fee is paid in full,
    /// so the exploit's check that a 100 RWD second fee was taken fails and the run
    /// is rolled back with nothing sent to the fee sink.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MyStaking staking = e.staking();
        MiniToken reward = e.reward();

        vm.expectRevert(bytes("second fee"));
        e.run();

        // The run was rolled back: the fee sink received nothing.
        assertEq(reward.balanceOf(SINK), 0, "no second fee");
        assertEq(reward.balanceOf(address(e)), 0, "rolled back");

        // The same state the exploit builds (1,000 RWD stored net) is now paid in full.
        reward.mint(address(staking), 1000 ether);
        staking.creditNet(address(this), 1000 ether);
        (uint256 payout, uint256 fee) = staking.claimableAmount(address(this));
        assertEq(fee, 0, "net balance is not charged again");
        assertEq(payout, 1000 ether, "full net payout");
        staking.claim();
        assertEq(staking.lastFee(), 0, "lastFee");
        assertEq(staking.lastPayout(), 1000 ether, "lastPayout");
        assertEq(reward.balanceOf(address(this)), 1000 ether, "user whole");
        assertEq(reward.balanceOf(SINK), 0, "sink empty");
    }

    /// The fee is still charged, exactly once, on rewards that have not paid it yet:
    /// 1,000 RWD net unclaimed + 500 RWD gross pending -> fee 50, payout 1,450.
    function test_patched_feeChargedOnceOnNewRewards() public {
        MiniToken reward = new MiniToken();
        MyStaking staking = new MyStaking(reward, SINK);
        reward.mint(address(staking), 1500 ether);
        staking.creditNet(address(this), 1000 ether);
        _setPending(staking, address(this), 500 ether);
        assertEq(staking.pending(address(this)), 500 ether, "pending set");

        (uint256 payout, uint256 fee) = staking.claimableAmount(address(this));
        assertEq(fee, 50 ether, "10% of pending only");
        assertEq(payout, 1450 ether, "net unclaimed + pending - fee");

        staking.claim();
        assertEq(reward.balanceOf(SINK), 50 ether, "fee sink");
        assertEq(reward.balanceOf(address(this)), 1450 ether, "user");
        assertEq(staking.unclaimedAmount(address(this)), 0, "unclaimed cleared");
        assertEq(staking.pending(address(this)), 0, "pending cleared");
        assertEq(reward.balanceOf(address(staking)), 0, "all paid out");

        // Only pending rewards: the full 10% fee applies as before.
        _setPending(staking, address(this), 200 ether);
        reward.mint(address(staking), 200 ether);
        staking.claim();
        assertEq(staking.lastFee(), 20 ether, "fee on pending");
        assertEq(staking.lastPayout(), 180 ether, "payout on pending");
    }
}

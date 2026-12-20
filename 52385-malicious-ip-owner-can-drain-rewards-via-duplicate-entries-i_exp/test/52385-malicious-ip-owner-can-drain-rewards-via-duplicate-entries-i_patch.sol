// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): EvenSplitGroupPool.distributeRewards
// scores each ip inside the payout loop and writes rewardDebt immediately, as Story shipped
// in protocol-core-v1 commit 110175ae. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs. EvenSplitGroupPoolFixed is unchanged.
import "../patch/src/test/52385-malicious-ip-owner-can-drain-rewards-via-duplicate-entries-i.sol";

// Patch verification for finding 52385 (duplicate ip entries drain EvenSplitGroupPool).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52385-malicious-ip-owner-can-drain-rewards-via-duplicate-entries-i_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding52385PatchTest is Test {
    address internal constant ALICE = 0x1111111111111111111111111111111111111111;
    address internal constant BOB = 0x2222222222222222222222222222222222222222;
    address internal constant CAROL = 0x3333333333333333333333333333333333333333;

    /// Same attack, patched pool: the repeated ip is paid 5 once, so the exploit's
    /// check that it took 15 reverts. Replaying the same claim on a fresh pool leaves
    /// the other 10 in the pool.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("one ip took 15"));
        e.run();

        Token token = new Token();
        EvenSplitGroupPool pool = new EvenSplitGroupPool(token);
        GroupingModule module = new GroupingModule(pool);
        address[] memory ids = new address[](3);
        ids[0] = ALICE;
        ids[1] = ALICE;
        ids[2] = ALICE;
        uint256[] memory rewards = module.claimReward(ids);

        assertEq(rewards[0], 5 ether, "first copy paid");
        assertEq(rewards[1], 0, "second copy skipped");
        assertEq(rewards[2], 0, "third copy skipped");
        assertEq(token.balanceOf(ALICE), 5 ether, "alice received 5");
        assertEq(token.balanceOf(address(pool)), 10 ether, "the other 10 stays");
        assertEq(pool.totalPaid(), 5 ether, "paid 5");
        assertEq(pool.transfers(), 1, "one transfer");
        assertEq(pool.rewardDebt(ALICE), 5 ether, "debt recorded once");

        console2.log("patched alice", token.balanceOf(ALICE));
        console2.log("patched pool", token.balanceOf(address(pool)));
        console2.log("patched totalPaid", pool.totalPaid());
    }

    /// A unique list still pays each of the three members 5, and a later claim of an
    /// already-paid ip pays 0.
    function test_patched_uniqueListPaysEachMember() public {
        Token token = new Token();
        EvenSplitGroupPool pool = new EvenSplitGroupPool(token);
        GroupingModule module = new GroupingModule(pool);

        address[] memory ids = new address[](3);
        ids[0] = ALICE;
        ids[1] = BOB;
        ids[2] = CAROL;
        uint256[] memory rewards = module.claimReward(ids);

        assertEq(rewards[0], 5 ether, "alice share");
        assertEq(rewards[1], 5 ether, "bob share");
        assertEq(rewards[2], 5 ether, "carol share");
        assertEq(token.balanceOf(ALICE), 5 ether, "alice paid");
        assertEq(token.balanceOf(BOB), 5 ether, "bob paid");
        assertEq(token.balanceOf(CAROL), 5 ether, "carol paid");
        assertEq(token.balanceOf(address(pool)), 0, "pool emptied fairly");
        assertEq(pool.totalPaid(), 15 ether, "paid 15");
        assertEq(pool.transfers(), 3, "three transfers");

        uint256[] memory again = module.claimReward(ids);
        assertEq(again[0], 0, "alice already paid");
        assertEq(again[1], 0, "bob already paid");
        assertEq(again[2], 0, "carol already paid");
        assertEq(token.balanceOf(ALICE), 5 ether, "alice unchanged");
        assertEq(pool.totalPaid(), 15 ether, "no second payout");
    }
}

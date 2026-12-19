// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
// _distributeETHRewardsToUserForToken adds each payout to claimed[_user][_token]
// instead of overwriting the ledger with the amount just paid. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/43032-h-09-incorrect-accounting-in-syndicaterewardsprocessor-resul.sol";

// Patch verification for finding 43032 (claimed ledger overwritten with the last
// payout). The control (the attack succeeds on the original code) is the PoC's
// own test, test/43032-h-09-incorrect-accounting-in-syndicaterewardsprocessor-resul_exp.sol.
//
// Run offline: forge test --offline -vv
contract SyndicateRewardsRepeatClaimPatchTest is Test {
    /// Same attack, patched pool: the third claim pays 0, so the exploit's
    /// require that it paid out reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Depositor userA = e.userA();
        Depositor userB = e.userB();
        GiantMevAndFeesPool pool = e.pool();
        uint256 depositAmount = e.DEPOSIT_AMOUNT();
        uint256 rewardRound = e.REWARD_ROUND();

        vm.deal(address(userA), depositAmount);
        vm.deal(address(userB), depositAmount);
        userA.deposit(pool, depositAmount);
        userB.deposit(pool, depositAmount);

        vm.deal(address(pool), address(pool).balance + rewardRound);
        userA.claim(pool, address(userA));
        assertEq(userA.totalReceived(), 0.6 ether, "round 1 legitimate claim");

        vm.deal(address(pool), address(pool).balance + rewardRound);
        userA.claim(pool, address(userA));
        assertEq(userA.totalReceived(), 1.2 ether, "round 2 legitimate claim");
        assertEq(pool.claimed(address(userA), address(pool)), 1.2 ether, "claimed is the lifetime total");

        vm.expectRevert(bytes("repeat claim should have paid out despite no new reward"));
        e.run();

        // run() reverted, so the third claim's effects never stuck.
        assertEq(userA.totalReceived(), 1.2 ether, "userA kept the fair 1.2 ETH");
        assertEq(userB.totalReceived(), 0, "userB has not claimed yet");
        assertEq(pool.claimed(address(userA), address(pool)), 1.2 ether, "ledger unchanged by the failed third claim");
        assertEq(address(pool).balance, 5.2 ether, "pool still holds both stakes plus userB's 1.2 ETH share");

        // Replay the same third claim without the exploit's buggy-value check:
        // it pays 0, and userB can still take the remaining 1.2 ETH.
        uint256 before = userA.totalReceived();
        userA.claim(pool, address(userA));
        assertEq(userA.totalReceived(), before, "repeat claim pays 0");
        userB.claim(pool, address(userB));
        assertEq(userB.totalReceived(), 1.2 ether, "userB still receives the fair 1.2 ETH");
        assertEq(address(pool).balance, 4 ether, "only the two 2 ETH stakes remain");
    }

    /// Honest users: two equal holders who each claim after every round are paid
    /// their fair 0.6 ETH increment, a holder who claims only at the end still
    /// receives the full 1.2 ETH share, and a repeat claim with nothing newly
    /// accrued pays 0.
    function test_patched_repeatedClaimsPayFairShare() public {
        GiantMevAndFeesPool pool = new GiantMevAndFeesPool();
        Depositor a = new Depositor();
        Depositor b = new Depositor();

        vm.deal(address(a), 2 ether);
        vm.deal(address(b), 2 ether);
        a.deposit(pool, 2 ether);
        b.deposit(pool, 2 ether);

        vm.deal(address(pool), address(pool).balance + 1.2 ether);
        a.claim(pool, address(a));
        b.claim(pool, address(b));
        assertEq(a.totalReceived(), 0.6 ether, "A round 1");
        assertEq(b.totalReceived(), 0.6 ether, "B round 1");

        vm.deal(address(pool), address(pool).balance + 1.2 ether);
        a.claim(pool, address(a));
        b.claim(pool, address(b));
        assertEq(a.totalReceived(), 1.2 ether, "A round 2");
        assertEq(b.totalReceived(), 1.2 ether, "B round 2");
        assertEq(pool.claimed(address(a), address(pool)), 1.2 ether, "A lifetime claimed");
        assertEq(pool.claimed(address(b), address(pool)), 1.2 ether, "B lifetime claimed");

        uint256 beforeA = a.totalReceived();
        a.claim(pool, address(a));
        assertEq(a.totalReceived(), beforeA, "repeat claim with no new reward pays 0");
        assertEq(address(pool).balance, 4 ether, "stakes remain");
    }
}

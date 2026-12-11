// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GondiPool.deployWithdrawalQueue
// deletes _queueAccounting[lastQueueIndex] next to the outstanding-value caches it already
// clears, the fix Gondi shipped for Code4rena 2024-04 H-07. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/35209-h-07-deploywithdrawalqueue-need-to-clear-queueaccountinglas.sol";

// Patch verification for finding 35209 (Gondi deployWithdrawalQueue leaves the recycled
// slot's queue accounting). The control (the attack pays 32 USDC on the original code) is
// the PoC's own test, test/35209-h-07-deploywithdrawalqueue-need-to-clear-queueaccountinglas_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35209PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched pool: the third deploy clears index 0's accounting, the
    /// recycled queue is paid nothing, so run()'s check that the attacker withdrew
    /// 32 USDC fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PoolAsset asset = e.asset();
        GondiPool pool = e.pool();

        vm.expectRevert(bytes("unearned"));
        e.run();

        // Rolled back: the attacker holds nothing, the pool holds nothing, no state moved.
        assertEq(asset.balanceOf(ATTACKER), 0, "attacker got nothing");
        assertEq(asset.totalSupply(), 0, "no USDC was minted");
        assertEq(pool.totalSupply(), 0, "no shares");
        assertEq(e.attackerGot(), 0, "attackerGot not recorded");

        // The same calls without run()'s final require: the recycled queue is paid 0,
        // queue 2 still gets its 20 USDC slice, the attacker's receipt withdraws 0, and
        // the 80 USDC remainder stays in the pool.
        e.runOn(IGondiPool(address(pool)), asset);
        address recycled = pool.queueAddress(0);
        assertEq(pool.thisQueueFraction(0), 0, "index 0 accounting deleted");
        assertEq(pool.thisQueueFraction(2), 2e19, "queue 2 fraction unchanged");
        assertEq(e.unearned(), 0, "recycled queue was paid nothing");
        assertEq(e.legitSlice(), 20 ether, "queue 2 still receives 20");
        assertEq(e.attackerGot(), 0, "attacker withdrew 0");
        assertEq(asset.balanceOf(ATTACKER), 0, "attacker balance 0");
        assertEq(asset.balanceOf(recycled), 0, "recycled queue holds nothing");
        // Pool after the run: 100 + 40 + 25 + 8 deposited, 40 + 25 + 20 paid out pro rata
        // at the three deploys, 100 repaid, 20 sent to queue 2.
        assertEq(asset.balanceOf(address(pool)), 168 ether, "the 80 USDC remainder stays in the pool");

        console2.log("patched unearned", e.unearned());
        console2.log("patched legit slice", e.legitSlice());
        console2.log("patched attacker", e.attackerGot());
        console2.log("pool balance", asset.balanceOf(address(pool)));
    }

    /// The patched pool still runs the withdrawal-queue cycle for honest users: each
    /// deploy records the cohort's fraction, pays it its pro-rata liquidity, rotates the
    /// pending index, and a repayment is split between the active queues as designed.
    function test_patched_queueRotationAndClaimsStillWork() public {
        PoolAsset asset = new PoolAsset();
        GondiPool pool = new GondiPool(asset);
        asset.mint(address(this), 300 ether);
        asset.approve(address(pool), type(uint256).max);

        assertEq(pool.deposit(100 ether), 100 ether, "first deposit 1:1");

        // Cohort A: 40 of 100 shares at index 0.
        uint256 idA = pool.requestWithdraw(40 ether);
        address queueA = pool.queueAddress(0);
        pool.deployWithdrawalQueue();
        assertEq(pool.thisQueueFraction(0), 4e19, "cohort A fraction");
        assertEq(asset.balanceOf(queueA), 40 ether, "cohort A paid its 40 liquid");
        assertEq(pool.totalSupply(), 60 ether, "supply after A");

        // Cohort B: 15 of 60 shares at index 1.
        uint256 idB = pool.requestWithdraw(15 ether);
        address queueB = pool.queueAddress(1);
        pool.deployWithdrawalQueue();
        assertEq(pool.thisQueueFraction(1), 25e18, "cohort B fraction 15/60");
        assertEq(asset.balanceOf(queueB), 15 ether, "cohort B paid its 15 liquid");
        assertEq(pool.thisQueueFraction(2), 0, "new pending slot starts empty");

        // A repayment booked on queue 0 is split: A takes 40%, B 25% of the rest.
        pool.noteRepayment(0, 100 ether);
        pool.queueClaimAll();
        assertEq(asset.balanceOf(queueA), 80 ether, "A: 40 + 40 of the repayment");
        assertEq(asset.balanceOf(queueB), 30 ether, "B: 15 + 15 of the remaining 60");

        // Receipts redeem their full queue balances.
        assertEq(WithdrawalQueue(queueA).withdraw(address(this), idA), 80 ether, "A withdraws 80");
        assertEq(WithdrawalQueue(queueB).withdraw(address(this), idB), 30 ether, "B withdraws 30");

        // Third deploy wraps to index 0: its old accounting is cleared for the new queue.
        pool.requestWithdraw(9 ether);
        pool.deployWithdrawalQueue();
        assertEq(pool.thisQueueFraction(2), 2e19, "cohort C fraction 9/45");
        assertEq(pool.thisQueueFraction(0), 0, "recycled index 0 starts empty");
        assertTrue(pool.queueAddress(0) != queueA, "fresh queue contract at index 0");
    }
}

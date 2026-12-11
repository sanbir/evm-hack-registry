// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RAACMinter._processMintedRewards
// loads poolInfo as a storage pointer and _depositPendingReward takes the pool by storage,
// as Pashov's H-13 recommendation asks. A failed deposit therefore leaves pendingRewards on
// the pool. Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/66175-h-13-permanent-loss-of-rewards-when-distribution-fails-pasho.sol";

// Patch verification for finding 66175 (failed distribution drops a pool's rewards).
// The control (the 400 is lost on the original code) is the PoC's own test,
// test/66175-h-13-permanent-loss-of-rewards-when-distribution-fails-pasho_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66175PatchTest is Test {
    /// Same run, patched minter: Pool A's 400 is kept in storage pendingRewards, so the
    /// exploit's check that no retry balance exists fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RaacToken token = e.token();
        RewardsReceiver poolA = e.poolA();
        RewardsReceiver poolB = e.poolB();
        RAACMinter minter = e.minter();

        vm.expectRevert(bytes("no retry balance"));
        e.run();

        // The run was rolled back: nothing is stuck in the minter.
        assertEq(token.balanceOf(address(minter)), 0, "no stuck RAAC");
        assertEq(e.stuck(), 0, "stuck not recorded");
        assertEq(poolA.received(), 0, "A untouched");
        assertEq(poolB.received(), 0, "B untouched");

        // The same steps the exploit takes, outside its final checks: the failed pool's
        // share is now recorded and can be paid once its receiver accepts.
        token.mint(address(minter), 1000);
        minter.fundExcess(1000);
        minter.process();
        assertEq(poolA.received(), 0, "A deposit still fails");
        assertEq(poolB.received(), 600, "B paid 600");
        assertEq(minter.pendingOf(address(poolB)), 0, "B pending cleared after success");
        assertEq(minter.excessTokens(), 0, "excess cleared");
        assertEq(minter.pendingOf(address(poolA)), 400, "A's 400 kept in storage");
        assertEq(token.balanceOf(address(minter)), 400, "tokens back the recorded pending");
        console2.log("patched pendingOf(poolA)", minter.pendingOf(address(poolA)));

        poolA.setFail(false);
        minter.flush(address(poolA));
        assertEq(poolA.received(), 400, "retry pays A");
        assertEq(token.balanceOf(address(minter)), 0, "minter empty");
        assertEq(minter.pendingOf(address(poolA)), 0, "pending cleared");
    }

    /// Honest distribution through the patched path: both pools accept, each gets its
    /// weight's share, pending balances are cleared and a second round adds up correctly.
    function test_patched_distributionPaysEveryPool() public {
        RaacToken token = new RaacToken();
        RewardsReceiver poolA = new RewardsReceiver(token, false);
        RewardsReceiver poolB = new RewardsReceiver(token, false);
        RAACMinter minter = new RAACMinter(token, address(poolA), 2, address(poolB), 3, false);

        token.mint(address(minter), 1000);
        minter.fundExcess(1000);
        minter.process();
        assertEq(poolA.received(), 400, "A paid 400");
        assertEq(poolB.received(), 600, "B paid 600");
        assertEq(minter.pendingOf(address(poolA)), 0, "A pending cleared");
        assertEq(minter.pendingOf(address(poolB)), 0, "B pending cleared");
        assertEq(token.balanceOf(address(minter)), 0, "minter empty");

        // A failed round accumulates, and the next successful round pays old + new.
        poolA.setFail(true);
        token.mint(address(minter), 500);
        minter.fundExcess(500);
        minter.process();
        assertEq(minter.pendingOf(address(poolA)), 200, "A owed 200");
        assertEq(poolB.received(), 900, "B paid 300 more");

        poolA.setFail(false);
        token.mint(address(minter), 500);
        minter.fundExcess(500);
        minter.process();
        assertEq(poolA.received(), 800, "A paid 400 + 200 old + 200 new");
        assertEq(poolB.received(), 1200, "B paid 300 more");
        assertEq(minter.pendingOf(address(poolA)), 0, "A pending cleared");
        assertEq(token.balanceOf(address(minter)), 0, "minter empty");
    }
}

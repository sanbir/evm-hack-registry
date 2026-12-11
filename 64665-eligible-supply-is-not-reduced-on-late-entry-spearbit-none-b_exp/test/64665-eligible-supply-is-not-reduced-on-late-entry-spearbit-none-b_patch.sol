// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardsEngine._handleInflow
// no longer disqualifies an account on a late inflow. It records the late tokens in
// `lateInflow` (never added to currentEligibleSupply) and the accrual paths credit only
// the earning balance (balance - lateInflow), the fix Buck Labs shipped in commit 559b098.
// Everything else is byte-for-byte the vulnerable file, including RewardsEngineFixed and
// the Exploit and the run it performs.
import "../patch/src/test/64665-eligible-supply-is-not-reduced-on-late-entry-spearbit-none-b.sol";

// Patch verification for finding 64665 (eligible supply is not reduced on late entry).
// The control (the denominator is inflated and 600,000 reward tokens are stranded on the
// original code) is the PoC's own test,
// test/64665-eligible-supply-is-not-reduced-on-late-entry-spearbit-none-b_exp.sol.
//
// Run offline: forge test --offline -vv
contract EligibleSupplyLateEntryPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant A = address(0xAAAA);
    address internal constant B = address(0xBBBB);
    address internal constant C = address(0xCCCC);
    uint256 internal constant REWARD = 1_320_000 ether;

    /// Same run, patched engine: the denominator equals the sum of earned units, the whole
    /// reward is paid out, and the exploit's "something is stranded" check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        address engineAddr = e.engineAddr();
        MiniToken marker = MiniToken(e.markerAddr());

        vm.expectRevert(bytes("no stranded remainder"));
        e.run();

        // The run was rolled back: nothing marked as locked at the sink.
        assertEq(marker.balanceOf(SINK), 0, "nothing marked as locked");

        // Replay the exploit's exact sequence against the patched engine it deployed.
        RewardsEngine engine = RewardsEngine(engineAddr);
        MiniToken reward = engine.rewardToken();
        engine.setEpoch(100, 1100);
        engine.fund(REWARD);
        engine.setNow(0);
        engine.notifyInflow(A, 100 ether);
        engine.notifyInflow(C, 100 ether);
        engine.setNow(100);
        engine.checkpoint();
        engine.notifyInflow(A, 100 ether); // late inflow: tracked as non-earning, A is not disqualified

        assertTrue(engine.eligibleOf(A), "A keeps earning on its pre-checkpoint balance");
        assertEq(engine.currentEligibleSupply(), 200 ether, "late 100 not added to eligible supply");

        engine.setNow(1100);
        address[] memory accts = new address[](2);
        accts[0] = A;
        accts[1] = C;
        uint256 paid = engine.distribute(accts, REWARD);

        // Denominator == sum of the units the accounts actually earned.
        uint256 sumUnits = engine.accruedUnitsOf(A) + engine.accruedUnitsOf(C);
        assertEq(engine.globalEligibleUnits(), sumUnits, "denominator == sum of earned units");
        assertEq(engine.globalEligibleUnits(), 220_000 ether, "200 x 1100 s");
        assertEq(engine.accruedUnitsOf(A), 110_000 ether, "A: 100 earning tokens x 1100 s");
        assertEq(engine.accruedUnitsOf(C), 110_000 ether, "C: 100 x 1100 s");

        // The whole reward is distributed; nothing is locked in the engine.
        assertEq(paid, REWARD, "full reward paid");
        assertEq(reward.balanceOf(A), 660_000 ether, "A paid for its earning balance");
        assertEq(reward.balanceOf(C), 660_000 ether, "C paid its pro-rata share");
        assertEq(reward.balanceOf(engineAddr), 0, "nothing stranded");
        console2.log("patched globalEligibleUnits / 1e18", engine.globalEligibleUnits() / 1e18);
        console2.log("patched paid C / 1e18", reward.balanceOf(C) / 1e18);
        console2.log("patched stranded", reward.balanceOf(engineAddr));
    }

    /// A late newcomer earns nothing this epoch and dilutes nobody: the late tokens never
    /// enter the denominator, so the eligible holders split the whole reward.
    function test_patched_lateNewcomerEarnsNothingAndNothingStrands() public {
        (RewardsEngine engine, MiniToken reward) = _newEngine();

        engine.setNow(0);
        engine.notifyInflow(A, 300 ether);
        engine.notifyInflow(C, 100 ether);
        engine.setNow(100);
        engine.notifyInflow(B, 1_000 ether); // late newcomer
        assertEq(engine.currentEligibleSupply(), 400 ether, "newcomer not in eligible supply");

        engine.setNow(1100);
        address[] memory accts = new address[](3);
        accts[0] = A;
        accts[1] = B;
        accts[2] = C;
        uint256 paid = engine.distribute(accts, REWARD);

        assertEq(engine.accruedUnitsOf(B), 0, "late tokens earn nothing this epoch");
        assertEq(
            engine.globalEligibleUnits(),
            engine.accruedUnitsOf(A) + engine.accruedUnitsOf(C),
            "denominator == sum of earned units"
        );
        assertEq(reward.balanceOf(A), 990_000 ether, "A: 3/4");
        assertEq(reward.balanceOf(C), 330_000 ether, "C: 1/4");
        assertEq(reward.balanceOf(B), 0, "B: nothing");
        assertEq(paid, REWARD, "full reward paid");
        assertEq(reward.balanceOf(address(engine)), 0, "nothing stranded");
        assertEq(engine.balanceOf(B), 1_000 ether, "B's balance is still recorded");
    }

    /// Honest pre-checkpoint flow: inflows before checkpointStart earn from the moment they
    /// arrive, pro rata by balance and time, exactly as before.
    function test_patched_preCheckpointInflowsEarnProRata() public {
        (RewardsEngine engine, MiniToken reward) = _newEngine();

        engine.setNow(0);
        engine.notifyInflow(A, 100 ether);
        engine.setNow(50);
        engine.checkpoint(); // settle [0,50] at the old supply first, as the PoC's own sequence does
        engine.notifyInflow(C, 100 ether); // still before checkpointStart (100): earns from t=50
        assertTrue(engine.eligibleOf(C), "C eligible");

        engine.setNow(1100);
        address[] memory accts = new address[](2);
        accts[0] = A;
        accts[1] = C;
        engine.distribute(accts, 2_150 ether);

        assertEq(engine.accruedUnitsOf(A), 110_000 ether, "A: 100 x 1100 s");
        assertEq(engine.accruedUnitsOf(C), 105_000 ether, "C: 100 x 1050 s");
        assertEq(engine.globalEligibleUnits(), 215_000 ether, "denominator");
        assertEq(reward.balanceOf(A), 1_100 ether, "A share");
        assertEq(reward.balanceOf(C), 1_050 ether, "C share");
        assertEq(reward.balanceOf(address(engine)), REWARD - 2_150 ether, "only the undistributed budget remains");
    }

    function _newEngine() internal returns (RewardsEngine engine, MiniToken reward) {
        reward = new MiniToken("Reward", "RWD");
        engine = new RewardsEngine(address(reward));
        engine.setEpoch(100, 1100);
        engine.fund(REWARD);
    }
}

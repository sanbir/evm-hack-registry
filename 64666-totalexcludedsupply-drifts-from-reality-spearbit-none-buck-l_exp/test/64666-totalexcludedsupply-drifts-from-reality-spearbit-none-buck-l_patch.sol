// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RewardsEngine._handleOutflow
// subtracts `amount` from totalExcludedSupply when the sender is excluded, and
// _handleInflow adds it when the recipient is excluded, the change Buck Labs shipped in
// commit 8105ffb (verified by Spearbit). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/64666-totalexcludedsupply-drifts-from-reality-spearbit-none-buck-l.sol";

// Patch verification for finding 64666 (totalExcludedSupply drifts from reality).
// The control (the drift bricks configureEpoch on the original code) is the PoC's own test,
// test/64666-totalexcludedsupply-drifts-from-reality-spearbit-none-buck-l_exp.sol.
//
// Run offline: forge test --offline -vv
contract TotalExcludedSupplyDriftPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    address internal constant WHALE = 0x0000000000000000000000000000000000000011;
    address internal constant ALICE = 0x0000000000000000000000000000000000000022;
    address internal constant BOB = 0x0000000000000000000000000000000000000033;

    uint256 internal constant WHALE_BAL = 1_000_000 ether;
    uint256 internal constant ALICE_BAL = 100_000 ether;
    uint256 internal constant REWARD_POOL = 50_000 ether;

    /// Same run, patched engine: burning the excluded whale's tokens also takes them out of
    /// totalExcludedSupply, so configureEpoch() does not underflow. The run's check that the
    /// epoch configuration reverted fails, and nothing is marked as locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("expected DoS: configureEpoch must revert"));
        e.run();

        // The run was rolled back: no locked reward marked at the sink, no DoS recorded.
        assertFalse(e.configureReverted(), "no DoS recorded");
        assertEq(e.lockedRewards(), 0, "no reward pool locked");
        assertEq(e.sinkMarkerBalance(), 0, "nothing marked at the sink");

        // The same sequence the exploit performs, against the patched engine: the epoch is
        // configured with the correct eligible supply and the reward pool is distributable.
        HookToken token = new HookToken("Strong", "STRX");
        RewardsEngine engine = new RewardsEngine(address(token));
        MiniToken rewardPool = new MiniToken("Reward USDC", "rUSDC");
        token.setEngine(address(engine));
        rewardPool.mint(address(engine), REWARD_POOL);

        token.mint(WHALE, WHALE_BAL);
        token.mint(ALICE, ALICE_BAL);
        engine.setAccountExcluded(WHALE, true);
        assertEq(engine.totalExcludedSupply(), WHALE_BAL, "whale excluded");

        token.burn(WHALE, WHALE_BAL);
        assertEq(engine.totalExcludedSupply(), 0, "burn left the excluded supply");
        assertEq(token.totalSupply(), ALICE_BAL, "real supply is Alice's");

        engine.configureEpoch();
        assertTrue(engine.epochConfigured(), "epoch configured");
        assertEq(engine.currentEligibleSupply(), ALICE_BAL, "eligible supply = Alice's 100,000e18");
        assertEq(rewardPool.balanceOf(address(engine)), REWARD_POOL, "reward pool ready to distribute");
        console2.log("patched currentEligibleSupply");
        console2.log(engine.currentEligibleSupply());
    }

    /// The patched hook keeps totalExcludedSupply equal to the sum of excluded balances
    /// through mints, transfers in both directions, burns and un-excluding, and the epoch
    /// denominator is always the non-excluded supply.
    function test_patched_excludedSupplyTracksBalances() public {
        HookToken token = new HookToken("Strong", "STRX");
        RewardsEngine engine = new RewardsEngine(address(token));
        token.setEngine(address(engine));

        token.mint(WHALE, WHALE_BAL);
        token.mint(ALICE, ALICE_BAL);
        engine.setAccountExcluded(WHALE, true);
        assertEq(engine.totalExcludedSupply(), WHALE_BAL, "exclusion adds the balance");

        // A mint to an excluded account (e.g. a reward mint) is excluded supply.
        token.mint(WHALE, 5_000 ether);
        assertEq(engine.totalExcludedSupply(), 1_005_000 ether, "mint to excluded counted");

        // Excluded -> non-excluded transfer leaves the excluded supply.
        vm.prank(WHALE);
        token.transfer(BOB, 200_000 ether);
        assertEq(engine.totalExcludedSupply(), 805_000 ether, "outflow from excluded");

        // Non-excluded -> excluded transfer joins it.
        vm.prank(ALICE);
        token.transfer(WHALE, 40_000 ether);
        assertEq(engine.totalExcludedSupply(), 845_000 ether, "inflow to excluded");

        // Transfers between non-excluded accounts do not touch it.
        vm.prank(BOB);
        token.transfer(ALICE, 10_000 ether);
        assertEq(engine.totalExcludedSupply(), 845_000 ether, "non-excluded transfer ignored");

        (uint256 whaleMirror,) = engine.accounts(WHALE);
        assertEq(whaleMirror, token.balanceOf(WHALE), "balance mirror still tracked");
        assertEq(engine.totalExcludedSupply(), token.balanceOf(WHALE), "excluded supply = excluded balance");

        engine.configureEpoch();
        assertEq(
            engine.currentEligibleSupply(),
            token.balanceOf(ALICE) + token.balanceOf(BOB),
            "eligible supply = non-excluded holders"
        );

        // Un-excluding removes exactly the current balance; nothing is left behind.
        engine.setAccountExcluded(WHALE, false);
        assertEq(engine.totalExcludedSupply(), 0, "un-exclude clears it");
        vm.prank(WHALE);
        token.transfer(BOB, 1 ether);
        assertEq(engine.totalExcludedSupply(), 0, "non-excluded again");
        engine.configureEpoch();
        assertEq(engine.currentEligibleSupply(), token.totalSupply(), "everything eligible");
    }
}

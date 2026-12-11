// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): zeroForOneCreditRewards seeds the
// down iterator with `tick + 1`, so the iterator is inclusive of the start tick and the boundary
// tick's liquidityNet is applied, the fix Sorella shipped in l2-angstrom commit c01b6c7
// (TickIteratorLib.reset: `self.currentTick = startTick + 1`). Everything else, including the
// Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/63008-all-rewards-can-be-stolen-due-to-incorrect-active-liquidity.sol";

// Patch verification for finding 63008 (boundary-tick active liquidity in TickIteratorDown).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63008-all-rewards-can-be-stolen-due-to-incorrect-active-liquidity_exp.sol.
//
// Run offline: forge test --offline -vv
contract SorellaRewardsTheftPatchTest is Test {
    address constant LP = address(0x1001);
    address constant ATTACKER = address(0xA771);

    /// Same attack, patched iterator: the attacker's JIT position only earns its pro-rata half
    /// of the credited tax, the same as the honest LP, so the PoC's own
    /// `require(rewardsStolen > honestPending)` fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        AngstromL2Rewards angstrom = e.angstrom();

        vm.expectRevert(bytes("attacker out-earned honest LP"));
        e.run();

        assertEq(token.balanceOf(address(e)), 0, "attacker holds no rewards");
        assertEq(token.totalSupply(), 0, "no rewards paid out");
        assertEq(e.rewardsStolen(), 0, "rewardsStolen not recorded");
        assertEq(angstrom.globalGrowthX128(), 0, "no growth credited");
    }

    /// The same call sequence, step by step (without the PoC's final requires): with the
    /// boundary tick applied, active liquidity is L + L' = 2e18, so the attacker's L' = L earns
    /// exactly half of the 1000e18 tax and the honest LP earns the other half.
    function test_patched_attackOnlyEarnsProRataShare() public {
        RewardToken token = new RewardToken();
        AngstromL2Rewards angstrom = new AngstromL2Rewards(10, 20);

        angstrom.addLiquidity(LP, 0, 50, 1e18);
        angstrom.fundRewards(1000e18);
        angstrom.setCurrentTick(20);
        angstrom.addLiquidity(ATTACKER, 10, 20, 1e18);
        angstrom.zeroForOneCreditRewards(1000e18);

        // growth per unit of liquidity = 1000e18 * 1e18 / (1e18 + 1e18)
        assertEq(angstrom.globalGrowthX128(), 500e18, "growth uses L + L'");

        angstrom.removeLiquidity(ATTACKER, 10, 20, 1e18);
        uint256 stolen = angstrom.claimTo(ATTACKER, 10, 20, address(this), token);
        uint256 honest = angstrom.claimTo(LP, 0, 50, LP, token);

        assertEq(stolen, 500e18, "attacker gets only its pro-rata half of the tax");
        assertEq(honest, 500e18, "honest LP keeps its half");
        assertEq(stolen, honest, "equal liquidity, equal reward");
        assertEq(token.balanceOf(LP), 500e18, "honest LP paid");
    }

    /// Honest LPs on a boundary: two LPs with 1e18 on [0,50) and 3e18 on [10,20), tick on the
    /// upper bound 20. The credit crosses tick 20, counts both positions and splits the tax 1:3.
    function test_patched_boundaryCreditSplitsProRata() public {
        RewardToken token = new RewardToken();
        AngstromL2Rewards angstrom = new AngstromL2Rewards(10, 20);
        address lpA = address(0xA);
        address lpB = address(0xB);

        angstrom.addLiquidity(lpA, 0, 50, 1e18);
        angstrom.addLiquidity(lpB, 10, 20, 3e18);
        assertEq(angstrom.activeLiquidity(), 1e18, "[10,20) is not active at tick 20");

        angstrom.zeroForOneCreditRewards(100e18);
        assertEq(angstrom.globalGrowthX128(), 25e18, "100e18 tax over 4e18 liquidity");
        assertEq(angstrom.rewardBalance(), 100e18, "tax credited to the pool");

        uint256 a = angstrom.claimTo(lpA, 0, 50, lpA, token);
        uint256 b = angstrom.claimTo(lpB, 10, 20, lpB, token);
        assertEq(a, 25e18, "lpA: 1/4 of the tax");
        assertEq(b, 75e18, "lpB: 3/4 of the tax");
        assertEq(a + b, 100e18, "exactly the tax is paid out");
        assertEq(angstrom.rewardBalance(), 0, "nothing over-distributed");
    }
}

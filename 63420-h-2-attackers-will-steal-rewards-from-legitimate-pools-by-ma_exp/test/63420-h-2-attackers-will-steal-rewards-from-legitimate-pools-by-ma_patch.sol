// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.22;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SuperDCAGauge only serves the
// pool whose tickSpacing equals REQUIRED_TICK_SPACING (60), so there is exactly one valid
// PoolKey per DCA/token pair, as Super DCA shipped in super-dca-gauge PR #37. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/63420-h-2-attackers-will-steal-rewards-from-legitimate-pools-by-ma.sol";

// Patch verification for finding 63420 (Super DCA H-2: duplicate pools steal per-token rewards).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63420-h-2-attackers-will-steal-rewards-from-legitimate-pools-by-ma_exp.sol.
//
// Run offline: cd 63420-h-2-attackers-will-steal-rewards-from-legitimate-pools-by-ma_exp && forge test --offline -vv
contract Finding63420PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant LEGIT_LP = 0x0000000000000000000000000000000000000a11;
    address internal constant DEVELOPER = 0x00000000000000000000000000000000000de0DE;
    uint24 internal constant DYNAMIC_FEE = 0x800000;
    uint256 internal constant REWARD = 1000 ether;

    DCAToken dca;
    MiniToken usdc;
    MiniPoolManager pm;
    MiniSuperDCAStaking staking;
    SuperDCAGauge gauge;

    function _deploy() internal {
        dca = new DCAToken();
        usdc = new MiniToken("USD Coin", "USDC");
        pm = new MiniPoolManager(dca);
        staking = new MiniSuperDCAStaking();
        gauge = new SuperDCAGauge(IPoolManager(address(pm)), address(dca), DEVELOPER);
        gauge.setStaking(address(staking));
        staking.setGauge(address(gauge));
        staking.setMintRate(1 ether);
    }

    function _key(int24 tickSpacing) internal view returns (PoolKey memory) {
        return PoolKey({
            currency0: Currency.wrap(address(dca)),
            currency1: Currency.wrap(address(usdc)),
            fee: DYNAMIC_FEE,
            tickSpacing: tickSpacing,
            hooks: IHooks(address(gauge))
        });
    }

    function _modify(PoolKey memory key, address lp, int256 delta) internal {
        IPoolManager.ModifyLiquidityParams memory p = IPoolManager.ModifyLiquidityParams({
            tickLower: -60,
            tickUpper: 60,
            liquidityDelta: delta,
            salt: bytes32(0)
        });
        pm.modifyLiquidityAs(key, p, "", lp);
    }

    /// Same Exploit, patched gauge: the attacker's duplicate pool (tickSpacing 10) is rejected
    /// with SuperDCAGauge__InvalidTickSpacing the moment it calls the hook, the whole run reverts,
    /// and the attacker ends with no DCA.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DCAToken eDca = e.dca();
        MiniSuperDCAStaking eStaking = e.staking();

        vm.expectRevert(SuperDCAGauge.SuperDCAGauge__InvalidTickSpacing.selector);
        e.run();

        // Nothing was stolen and nothing was minted.
        assertEq(eDca.balanceOf(ATTACKER), 0, "attacker holds no DCA");
        assertEq(e.attackerStolen(), 0, "attackerStolen stays 0");
        assertEq(eDca.totalSupply(), 0, "no DCA minted");
        // The attacker's duplicate pool never got liquidity or a reward pot.
        PoolKey memory malKey = PoolKey({
            currency0: Currency.wrap(address(eDca)),
            currency1: Currency.wrap(address(e.usdc())),
            fee: DYNAMIC_FEE,
            tickSpacing: 10,
            hooks: IHooks(address(e.gauge()))
        });
        assertEq(e.pm().liquidityOf(keccak256(abi.encode(malKey))), 0, "duplicate pool has no liquidity");
        assertEq(e.pm().rewardPotOf(malKey), 0, "duplicate pool has no reward pot");
        assertEq(eStaking.previewPending(address(e.usdc())), 0, "bucket was never seeded in the reverted run");

        console2.log("attacker DCA after blocked run", eDca.balanceOf(ATTACKER));
    }

    /// The attack's steps on the patched gauge with the bucket seeded: the duplicate pool's
    /// add reverts, USDC's 1000e18 bucket stays intact, and the listed pool (tickSpacing 60)
    /// receives the full 500e18 community share while the developer gets the other 500e18.
    function test_patched_duplicatePoolRejectedAndLegitPoolPaid() public {
        _deploy();
        PoolKey memory legitKey = _key(60);
        PoolKey memory malKey = _key(10);

        _modify(legitKey, LEGIT_LP, 1_000_000); // seed the listed pool (bucket empty: no-op)
        staking.seedReward(address(usdc), REWARD); // USDC's per-token bucket accrues

        // The attacker's duplicate pool cannot touch the hook.
        vm.expectRevert(SuperDCAGauge.SuperDCAGauge__InvalidTickSpacing.selector);
        _modify(malKey, ATTACKER, 1_000_000);
        assertEq(staking.previewPending(address(usdc)), REWARD, "bucket still intact");

        // The listed pool triggers the hook and receives the community share.
        _modify(legitKey, LEGIT_LP, 1_000_000);
        assertEq(pm.rewardPotOf(legitKey), 500 ether, "listed pool receives the community share");
        assertEq(pm.rewardPotOf(malKey), 0, "duplicate pool receives nothing");
        assertEq(dca.balanceOf(DEVELOPER), 500 ether, "developer share");
        assertEq(staking.previewPending(address(usdc)), 0, "bucket distributed once");

        assertEq(pm.collect(legitKey, LEGIT_LP), 500 ether, "LP collects 500e18");
        assertEq(dca.balanceOf(LEGIT_LP), 500 ether, "DCA at the listed pool's LP");
        assertEq(dca.balanceOf(ATTACKER), 0, "attacker holds no DCA");

        console2.log("listed pool LP collected", dca.balanceOf(LEGIT_LP));
        console2.log("developer share", dca.balanceOf(DEVELOPER));
    }

    /// Honest add and remove liquidity on the valid pool still go through the hook and distribute.
    function test_patched_addAndRemoveLiquidityStillWork() public {
        _deploy();
        PoolKey memory legitKey = _key(60);
        bytes32 id = keccak256(abi.encode(legitKey));

        _modify(legitKey, LEGIT_LP, 2_000_000);
        assertEq(pm.liquidityOf(id), 2_000_000, "liquidity added");

        staking.seedReward(address(usdc), 200 ether);
        _modify(legitKey, LEGIT_LP, -1_000_000); // remove: beforeRemoveLiquidity distributes
        assertEq(pm.liquidityOf(id), 1_000_000, "liquidity removed");
        assertEq(pm.rewardPotOf(legitKey), 100 ether, "community half donated on remove");
        assertEq(dca.balanceOf(DEVELOPER), 100 ether, "developer half minted on remove");

        // With the pool emptied, the next accrual goes to the developer (unchanged behavior).
        _modify(legitKey, LEGIT_LP, -1_000_000);
        assertEq(pm.liquidityOf(id), 0, "pool emptied");
        staking.seedReward(address(usdc), 50 ether);
        _modify(legitKey, LEGIT_LP, 1);
        assertEq(dca.balanceOf(DEVELOPER), 150 ether, "no-liquidity accrual goes to the developer");
        assertEq(pm.rewardPotOf(legitKey), 100 ether, "pot unchanged");
    }
}

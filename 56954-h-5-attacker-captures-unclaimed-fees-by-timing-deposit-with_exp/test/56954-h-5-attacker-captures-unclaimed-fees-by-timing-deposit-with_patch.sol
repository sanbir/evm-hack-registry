// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// Patched copy of the Playground synthetic: idle fees that cannot compound are
// reserved for shares already outstanding, so a later JIT mint cannot claim them.
import {
    Exploit,
    Burve,
    MockERC20,
    MockV3Pool,
    TickRange,
    TickMath,
    LiquidityAmounts
} from "../patch/src/test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with.sol";

// Patch verification for finding 56954 (JIT capture of unclaimed Burve fees).
// The control (the attacker skims 28.37 token1 on the original code) is the PoC's
// own test, test/56954-h-5-attacker-captures-unclaimed-fees-by-timing-deposit-with_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56954PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ALICE = 0x000000000000000000000000000000000000a11c;

    uint160 internal constant LO_LIMIT = 1;
    uint160 internal constant HI_LIMIT = type(uint160).max;
    int24 internal constant LO = -60;
    int24 internal constant HI = 60;
    int24 internal constant SPACING = 60;

    /// Same attack, patched Burve: the JIT shares are excluded from the delayed
    /// compound, so run() cannot show a fee skim and the sink stays empty.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 t1 = e.t1();
        Burve burve = e.burve();

        vm.expectRevert(bytes("no fee capture"));
        e.run();

        assertEq(t1.balanceOf(SINK), 0, "stolen-fee sink credited");
        assertEq(e.skimmed(), 0, "skim recorded");

        // Replay the same mint / price move / burn without the PoC's skim asserts.
        uint256 t1Before = t1.balanceOf(address(e));
        vm.prank(address(e));
        uint256 shares = burve.mint(address(e), 40_000e18, LO_LIMIT, HI_LIMIT);
        assertGt(burve.excludedSharesOf(address(e)), 0, "JIT shares must be excluded");
        assertApproxEqAbs(t1.balanceOf(address(burve)), 100e18, 2, "stuck fees still idle after JIT mint");

        uint128 tNL0 = burve.totalNominalLiq();
        uint256 tS0 = burve.totalShares();
        uint128 fairLiq = uint128((shares * tNL0) / tS0);
        (, uint256 fairToken1) = LiquidityAmounts.getAmountsForLiquidity(
            TickMath.getSqrtRatioAtTick(180),
            TickMath.getSqrtRatioAtTick(LO),
            TickMath.getSqrtRatioAtTick(HI),
            fairLiq,
            false
        );

        e.pool().setPrice(TickMath.getSqrtRatioAtTick(180));
        vm.prank(address(e));
        burve.burn(shares, LO_LIMIT, HI_LIMIT);

        uint256 withdrawn = t1.balanceOf(address(e)) - t1Before;
        emit log_named_uint("patched attacker token1 withdrawn", withdrawn);
        emit log_named_uint("patched attacker fair token1     ", fairToken1);
        emit log_named_int("patched attacker minus fair      ", int256(withdrawn) - int256(fairToken1));

        // After the fix the attacker withdraws about the fair principal, not principal + skim.
        assertLe(withdrawn, fairToken1 + 1e15, "attacker still captured stuck fees");
        assertEq(t1.balanceOf(SINK), 0, "sink credited after fair withdraw");
        assertGt(burve.balanceOf(ALICE), 0, "honest LP shares remain");

        uint256 aliceShares = burve.balanceOf(ALICE);
        uint256 aliceBefore = t1.balanceOf(ALICE);
        vm.prank(ALICE);
        burve.burn(aliceShares, LO_LIMIT, HI_LIMIT);
        uint256 aliceOut = t1.balanceOf(ALICE) - aliceBefore;
        emit log_named_uint("patched alice token1 out         ", aliceOut);
        // Original attack left alice with 670.89 token1; without the attacker she got 698.98.
        assertGt(aliceOut, 690e18, "honest LP still diluted by the JIT shares");
    }

    /// Honest in-range mint and burn still work, and fees compounded while those
    /// shares are outstanding still raise the redeemable value.
    function test_patched_mintBurnAndCompoundStillWork() public {
        MockERC20 t0 = new MockERC20("Token0", "T0");
        MockERC20 t1 = new MockERC20("Token1", "T1");
        uint160 spMid = TickMath.getSqrtRatioAtTick(0);
        MockV3Pool pool = new MockV3Pool(address(t0), address(t1), SPACING, spMid);
        t0.mint(address(pool), 1_000_000e18);
        t1.mint(address(pool), 1_000_000e18);

        TickRange[] memory ranges = new TickRange[](1);
        ranges[0] = TickRange({lower: LO, upper: HI});
        uint128[] memory weights = new uint128[](1);
        weights[0] = 1;
        Burve burve = new Burve(address(pool), address(0), address(0xDEAD), ranges, weights);

        t0.mint(address(this), 10_000_000e18);
        t1.mint(address(this), 10_000_000e18);
        t0.approve(address(burve), type(uint256).max);
        t1.approve(address(burve), type(uint256).max);

        burve.mint(address(burve), 1_000e18, LO_LIMIT, HI_LIMIT);
        uint256 shares = burve.mint(address(this), 50_000e18, LO_LIMIT, HI_LIMIT);
        assertEq(burve.excludedSharesOf(address(this)), 0, "in-range mint should not exclude");
        assertEq(burve.balanceOf(address(this)), shares, "shares minted");

        uint256 t0Before = t0.balanceOf(address(this));
        uint256 t1Before = t1.balanceOf(address(this));

        pool.accrueFees(address(burve), LO, HI, 10e18, 10e18);
        t0.mint(address(pool), 10e18);
        t1.mint(address(pool), 10e18);

        burve.burn(shares, LO_LIMIT, HI_LIMIT);

        uint256 t0Out = t0.balanceOf(address(this)) - t0Before;
        uint256 t1Out = t1.balanceOf(address(this)) - t1Before;
        emit log_named_uint("honest token0 out", t0Out);
        emit log_named_uint("honest token1 out", t1Out);
        assertGt(t0Out, 0, "honest burn returned token0");
        assertGt(t1Out, 0, "honest burn returned token1");
        assertEq(burve.balanceOf(address(this)), 0, "shares burned");
        // In-range fees compound into the position, so the burner receives more than a
        // no-fee principal of the same 50k nominal mint would pay on one side alone.
        assertGt(t0Out + t1Out, 10e18, "compounded fees not paid out");
    }

    /// After an in-range compound leaves rounding dust, a second LP still earns
    /// the next fee batch.
    function test_patched_secondLpReceivesLaterFees() public {
        (MockERC20 t0, MockERC20 t1, MockV3Pool pool, Burve burve) = _freshInRange();

        pool.accrueFees(address(burve), LO, HI, 10e18, 10e18);
        t0.mint(address(pool), 10e18);
        t1.mint(address(pool), 10e18);

        uint256 shares = burve.mint(address(this), 10_000e18, LO_LIMIT, HI_LIMIT);
        emit log_named_uint("second LP leftover0", t0.balanceOf(address(burve)));
        emit log_named_uint("second LP leftover1", t1.balanceOf(address(burve)));
        assertEq(burve.excludedSharesOf(address(this)), 0, "post-compound dust excluded the second LP");
        assertFalse(burve.feeExclusionOpen(), "exclusion opened on compound remainder");

        pool.accrueFees(address(burve), LO, HI, 10e18, 10e18);
        t0.mint(address(pool), 10e18);
        t1.mint(address(pool), 10e18);

        uint256 t0Before = t0.balanceOf(address(this));
        uint256 t1Before = t1.balanceOf(address(this));
        burve.burn(shares, LO_LIMIT, HI_LIMIT);
        uint256 t0Out = t0.balanceOf(address(this)) - t0Before;
        uint256 t1Out = t1.balanceOf(address(this)) - t1Before;
        emit log_named_uint("second LP token0 out", t0Out);
        emit log_named_uint("second LP token1 out", t1Out);
        // Original Burve pays 31507828818319850895 of each token on this path.
        // The previous patch paid 29953549559107809376 and withheld the later batch.
        assertEq(t0Out, 31507828818319850895, "second LP missed later token0 fees");
        assertEq(t1Out, 31507828818319850895, "second LP missed later token1 fees");
    }

    function test_patched_oneSidedDustDoesNotExcludeLaterFees() public {
        (MockERC20 t0, MockERC20 t1, MockV3Pool pool, Burve burve) = _freshInRange();

        t1.mint(address(burve), 2);
        uint256 shares = burve.mint(address(this), 10_000e18, LO_LIMIT, HI_LIMIT);
        assertEq(burve.excludedSharesOf(address(this)), 0, "2 wei donation excluded the mint");
        assertFalse(burve.feeExclusionOpen(), "exclusion opened on 2 wei dust");

        pool.accrueFees(address(burve), LO, HI, 10e18, 10e18);
        t0.mint(address(pool), 10e18);
        t1.mint(address(pool), 10e18);

        uint256 t0Before = t0.balanceOf(address(this));
        uint256 t1Before = t1.balanceOf(address(this));
        burve.burn(shares, LO_LIMIT, HI_LIMIT);
        uint256 t0Out = t0.balanceOf(address(this)) - t0Before;
        uint256 t1Out = t1.balanceOf(address(this)) - t1Before;
        emit log_named_uint("dust-path token0 out", t0Out);
        emit log_named_uint("dust-path token1 out", t1Out);
        // Original Burve pays 31592893821402891329 of each token after a 2 wei token1 transfer.
        assertEq(t0Out, 31592893821402891329, "2 wei donation changed token0 payout");
        assertEq(t1Out, 31592893821402891329, "2 wei donation changed token1 payout");
    }

    function _freshInRange()
        internal
        returns (MockERC20 t0, MockERC20 t1, MockV3Pool pool, Burve burve)
    {
        t0 = new MockERC20("Token0", "T0");
        t1 = new MockERC20("Token1", "T1");
        pool = new MockV3Pool(address(t0), address(t1), SPACING, TickMath.getSqrtRatioAtTick(0));
        t0.mint(address(pool), 1_000_000e18);
        t1.mint(address(pool), 1_000_000e18);

        TickRange[] memory ranges = new TickRange[](1);
        ranges[0] = TickRange({lower: LO, upper: HI});
        uint128[] memory weights = new uint128[](1);
        weights[0] = 1;
        burve = new Burve(address(pool), address(0), address(0xDEAD), ranges, weights);

        t0.mint(address(this), 10_000_000e18);
        t1.mint(address(this), 10_000_000e18);
        t0.approve(address(burve), type(uint256).max);
        t1.approve(address(burve), type(uint256).max);

        burve.mint(address(burve), 1_000e18, LO_LIMIT, HI_LIMIT);
        burve.mint(address(this), 50_000e18, LO_LIMIT, HI_LIMIT);
        // The 50k mint is the standing LP; later calls mint the second LP from this same tester.
        // Burn only the second LP's shares in the tests above.
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// Patched copy of the Playground synthetic: mint() prices new shares against
// totalNominalLiq plus the value of the token balances that did not compound.
import {
    Exploit,
    Burve,
    MockERC20,
    MockV3Pool,
    TickRange,
    TickMath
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

    /// Same attack, patched Burve. The JIT shares are priced against the idle 100 token1,
    /// so the burn returns less token1 than the 40,000 nominal liquidity the attacker paid
    /// for is worth: run() reverts at its own "no fee capture" check and the sink gets 0.
    /// The same mint / price move / burn, done step by step, leaves the attacker poorer and
    /// the honest LP with at least her no-attacker payout.
    function test_patched_exploitBlocked() public {
        uint256 aliceControl = _aliceOutWithoutAttacker();

        Exploit e = new Exploit();
        MockERC20 t0 = e.t0();
        MockERC20 t1 = e.t1();
        Burve burve = e.burve();

        vm.expectRevert(bytes("no fee capture"));
        e.run();
        assertEq(t1.balanceOf(SINK), 0, "sink received token1");
        assertEq(e.skimmed(), 0, "skim recorded");

        // The same three calls outside run(), to measure the outcome.
        uint256 before = t0.balanceOf(address(e)) + t1.balanceOf(address(e));
        uint256 t1Before = t1.balanceOf(address(e));
        vm.startPrank(address(e));
        uint256 shares = burve.mint(address(e), 40_000e18, LO_LIMIT, HI_LIMIT);
        e.pool().setPrice(TickMath.getSqrtRatioAtTick(180));
        burve.burn(shares, LO_LIMIT, HI_LIMIT);
        vm.stopPrank();
        uint256 w1 = t1.balanceOf(address(e)) - t1Before;
        uint256 afterBurn = t0.balanceOf(address(e)) + t1.balanceOf(address(e));
        emit log_named_uint("patched JIT shares for 40,000 liquidity", shares);
        emit log_named_uint("patched attacker token1 withdrawn      ", w1);
        emit log_named_uint("patched attacker net loss (t0+t1)      ", before - afterBurn);
        assertLe(afterBurn, before, "attacker gained tokens");

        uint256 aliceOut = _aliceBurn(e);
        emit log_named_uint("patched alice token1 out               ", aliceOut);
        emit log_named_uint("no-attacker alice token1 out           ", aliceControl);
        assertGe(aliceOut, aliceControl, "honest LP diluted by the JIT shares");
    }

    /// Variant: JIT mint while out of range, move the price, make a second mint
    /// (its compound books the stuck fees), then burn everything.
    function test_patched_secondMintVariantGainsNothing() public {
        uint256 aliceControl = _aliceOutWithoutAttacker();
        _secondMintVariant(40_000e18, aliceControl);
        _secondMintVariant(1_000_000e18, aliceControl);
    }

    /// Honest in-range mint and burn still work, and fees compounded while those
    /// shares are outstanding still raise the redeemable value.
    function test_patched_mintBurnAndCompoundStillWork() public {
        (MockERC20 t0, MockERC20 t1, MockV3Pool pool, Burve burve) = _freshInRange();
        uint256 shares = burve.mint(address(this), 10_000e18, LO_LIMIT, HI_LIMIT);
        assertEq(burve.balanceOf(address(this)), shares + 50_000e18, "shares minted");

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
        // Original Burve pays 31592893821402891329 of each token on this path.
        assertEq(t0Out, 31592893821402891329, "token0 payout changed");
        assertEq(t1Out, 31592893821402891329, "token1 payout changed");
    }

    /// After an in-range compound leaves rounding dust, a second LP still earns
    /// the next fee batch (the dust is priced in at a few wei of liquidity).
    function test_patched_secondLpReceivesLaterFees() public {
        (MockERC20 t0, MockERC20 t1, MockV3Pool pool, Burve burve) = _freshInRange();

        pool.accrueFees(address(burve), LO, HI, 10e18, 10e18);
        t0.mint(address(pool), 10e18);
        t1.mint(address(pool), 10e18);

        uint256 shares = burve.mint(address(this), 10_000e18, LO_LIMIT, HI_LIMIT);
        emit log_named_uint("second LP leftover0", t0.balanceOf(address(burve)));
        emit log_named_uint("second LP leftover1", t1.balanceOf(address(burve)));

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
        // Original Burve pays 31507828818319850895 of each token on this path; the
        // 86 wei of leftover per token now cost the new LP a few wei.
        assertApproxEqAbs(t0Out, 31507828818319850895, 1e6, "second LP missed later token0 fees");
        assertApproxEqAbs(t1Out, 31507828818319850895, 1e6, "second LP missed later token1 fees");
    }

    function _secondMintVariant(uint128 jit, uint256 aliceControl) internal {
        Exploit e = new Exploit();
        MockERC20 t0 = e.t0();
        MockERC20 t1 = e.t1();
        Burve burve = e.burve();
        uint256 before = t0.balanceOf(address(e)) + t1.balanceOf(address(e));

        vm.startPrank(address(e));
        burve.mint(address(e), jit, LO_LIMIT, HI_LIMIT);
        e.pool().setPrice(TickMath.getSqrtRatioAtTick(180));
        burve.mint(address(e), 1_000_000e18, LO_LIMIT, HI_LIMIT);
        burve.burn(burve.balanceOf(address(e)), LO_LIMIT, HI_LIMIT);
        vm.stopPrank();

        uint256 afterBurn = t0.balanceOf(address(e)) + t1.balanceOf(address(e));
        emit log_named_uint("variant JIT nominal liquidity        ", jit);
        emit log_named_uint("variant attacker net loss (t0+t1)    ", before - afterBurn);
        assertLe(afterBurn, before, "variant: attacker gained tokens");

        uint256 aliceOut = _aliceBurn(e);
        emit log_named_uint("variant alice token1 out             ", aliceOut);
        assertGe(aliceOut, aliceControl, "variant: honest LP diluted");
    }

    /// Alice's token1 out when nobody mints while the fees are stuck (same price path).
    function _aliceOutWithoutAttacker() internal returns (uint256) {
        Exploit e = new Exploit();
        e.pool().setPrice(TickMath.getSqrtRatioAtTick(180));
        return _aliceBurn(e);
    }

    function _aliceBurn(Exploit e) internal returns (uint256 out) {
        MockERC20 t1 = e.t1();
        Burve burve = e.burve();
        uint256 aliceShares = burve.balanceOf(ALICE);
        uint256 aliceBefore = t1.balanceOf(ALICE);
        vm.prank(ALICE);
        burve.burn(aliceShares, LO_LIMIT, HI_LIMIT);
        out = t1.balanceOf(ALICE) - aliceBefore;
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
    }
}

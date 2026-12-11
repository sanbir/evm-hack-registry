// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GTELaunchpadV2Pair.burn()
// pro-rates against balance - accruedLaunchpadFee{0,1}, the Code4rena H-03 recommended
// mitigation. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/64851-h-03-gtelaunchpadv2pairburn-over-estimates-distribution-amou.sol";

// Patch verification for finding 64851 (GTE H-03, burn over-claims accrued launchpad fees).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64851-h-03-gtelaunchpadv2pairburn-over-estimates-distribution-amou_exp.sol.
//
// Run offline: forge test --offline -vv
contract BurnFeeOverclaimPatchTest is Test {
    uint256 constant SEED = 1_000_000e18;
    uint112 constant FEE0 = 100_000e18;
    uint256 constant DEP = 100_000e18;
    address constant ALICE = address(0xA11CE);

    /// Same attack, patched pair: burn returns exactly the 100,000 token0 deposited, so
    /// the run's own harm check (out0 > dep0) fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 token0 = exploit.token0();
        GTELaunchpadV2Pair pair = exploit.pair();

        vm.expectRevert(bytes("harm not demonstrated: burn did not over-pay token0"));
        exploit.run();

        assertEq(exploit.stolenFeeShare(), 0, "no fee share stolen");
        assertEq(exploit.profit0(), 0, "no token0 profit");
        assertEq(token0.balanceOf(address(pair)), 0, "run rolled back: pair untouched");
        assertEq(pair.totalSupply(), 0, "run rolled back: no LP minted");
    }

    /// The attack's steps, outside the Exploit (no revert): mint then burn returns exactly
    /// the deposit, and the 100,000 token0 of accrued launchpad fees stay in the pair.
    function test_patched_mintBurnRoundTripLeavesFees() public {
        (MockERC20 t0, MockERC20 t1, GTELaunchpadV2Pair pair) = _seededPair();

        t0.transfer(address(pair), DEP);
        t1.transfer(address(pair), DEP);
        uint256 liq = pair.mint(address(this));
        assertEq(liq, DEP, "LP minted against reserves");

        pair.transfer(address(pair), liq);
        (uint256 out0, uint256 out1) = pair.burn(address(this));
        emit log_named_uint("out0", out0);
        emit log_named_uint("out1", out1);
        assertEq(out0, DEP, "token0 out == deposit, no fee share");
        assertEq(out1, DEP, "token1 out == deposit");

        assertEq(pair.accruedLaunchpadFee0(), FEE0, "fees still accrued");
        assertEq(t0.balanceOf(address(pair)), SEED + FEE0, "pair keeps reserves + fees");
        (uint112 r0, uint112 r1,) = pair.getReserves();
        assertEq(r0, SEED, "reserve0 restored");
        assertEq(r1, SEED, "reserve1 restored");
    }

    /// An honest LP (the seed provider) still redeems its full share of the reserves; only
    /// the distributor's accrued fees are left behind.
    function test_patched_honestLpRedeemsReserveShare() public {
        (MockERC20 t0, MockERC20 t1, GTELaunchpadV2Pair pair) = _seededPair();
        uint256 aliceLp = pair.balanceOf(ALICE);
        assertEq(aliceLp, SEED - pair.MINIMUM_LIQUIDITY(), "alice LP");

        vm.prank(ALICE);
        pair.transfer(address(pair), aliceLp);
        (uint256 out0, uint256 out1) = pair.burn(ALICE);

        assertEq(out0, aliceLp, "token0: pro-rata share of the 1,000,000 reserve");
        assertEq(out1, aliceLp, "token1: pro-rata share of the 1,000,000 reserve");
        assertEq(t0.balanceOf(ALICE), aliceLp, "alice paid token0");
        assertEq(t1.balanceOf(ALICE), aliceLp, "alice paid token1");
        // Left in the pair: the locked MINIMUM_LIQUIDITY share plus all accrued fees.
        assertEq(t0.balanceOf(address(pair)), FEE0 + pair.MINIMUM_LIQUIDITY(), "fees + min liquidity left");
    }

    function _seededPair() internal returns (MockERC20 t0, MockERC20 t1, GTELaunchpadV2Pair pair) {
        t0 = new MockERC20("Base", "BASE");
        t1 = new MockERC20("Quote", "QUOTE");
        pair = new GTELaunchpadV2Pair();
        pair.initialize(address(t0), address(t1), address(0xBEEF));
        t0.mint(address(this), SEED + FEE0 + DEP);
        t1.mint(address(this), SEED + DEP);
        t0.approve(address(pair), type(uint256).max);
        t1.approve(address(pair), type(uint256).max);
        // balances = 1.1M / 1M; reserves = 1M / 1M; 100k token0 accrued as launchpad fee
        pair.seed(SEED + FEE0, SEED, FEE0, 0, ALICE);
    }
}

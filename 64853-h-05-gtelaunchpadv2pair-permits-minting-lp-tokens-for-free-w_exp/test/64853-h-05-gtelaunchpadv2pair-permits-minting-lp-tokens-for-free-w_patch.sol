// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GTELaunchpadV2Pair.mint()
// subtracts the accrued launchpad fees from the measured deposit, as the Code4rena H-05
// recommendation says. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/64853-h-05-gtelaunchpadv2pair-permits-minting-lp-tokens-for-free-w.sol";

// Patch verification for finding 64853 (Code4rena 2025-08 GTE, H-05: free LP mint
// while launchpad fees are accrued). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/64853-h-05-gtelaunchpadv2pair-permits-minting-lp-tokens-for-free-w_exp.sol.
//
// Run offline: forge test --offline -vv
contract FreeMintPatchTest is Test {
    uint256 constant SEED = 1_000_000e18;
    uint112 constant FEE = 50_000e18;
    address constant SEED_LP = address(0xA11CE);

    MockERC20 t0;
    MockERC20 t1;
    GTELaunchpadV2Pair pair;

    /// Pool as the Exploit seeds it: 1,050,000 of each token, 50,000 of which are
    /// accrued launchpad fees, so the reserves are 1,000,000 each.
    function _seededPair() internal {
        t0 = new MockERC20("Base", "BASE");
        t1 = new MockERC20("Quote", "QUOTE");
        pair = new GTELaunchpadV2Pair();
        pair.initialize(address(t0), address(t1));
        t0.mint(address(this), SEED + FEE);
        t1.mint(address(this), SEED + FEE);
        pair.seed(SEED + FEE, SEED + FEE, FEE, FEE, SEED_LP);
    }

    /// Same attack, patched pair: the zero-deposit mint measures 0 tokens in, so it
    /// reverts with INSUFFICIENT_LIQUIDITY_MINTED and the whole run() is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        GTELaunchpadV2Pair p = exploit.pair();

        vm.expectRevert(bytes("INSUFFICIENT_LIQUIDITY_MINTED"));
        exploit.run();

        assertEq(exploit.freeLP(), 0, "no free LP");
        assertEq(exploit.stolen0(), 0, "no token0 stolen");
        assertEq(exploit.stolen1(), 0, "no token1 stolen");
        assertEq(p.balanceOf(address(exploit)), 0, "exploit holds no LP");
    }

    /// The attack's key step on an already-seeded pool, one call at a time: the
    /// no-transfer mint reverts and the pool, its fees and the LPs' shares are untouched.
    function test_patched_zeroDepositMintReverts() public {
        _seededPair();
        uint256 supplyBefore = pair.totalSupply();
        address attacker = makeAddr("attacker");

        vm.prank(attacker);
        vm.expectRevert(bytes("INSUFFICIENT_LIQUIDITY_MINTED"));
        pair.mint(attacker);

        assertEq(pair.balanceOf(attacker), 0, "attacker got no LP");
        assertEq(pair.totalSupply(), supplyBefore, "supply unchanged");
        assertEq(t0.balanceOf(address(pair)), SEED + FEE, "token0 in pool");
        assertEq(t1.balanceOf(address(pair)), SEED + FEE, "token1 in pool");
        assertEq(pair.accruedLaunchpadFee0(), FEE, "fee0 kept");
        assertEq(pair.accruedLaunchpadFee1(), FEE, "fee1 kept");
    }

    /// An honest deposit still mints LP, priced on the deposit only (not on the fees):
    /// 100,000 of each into 1,000,000 reserves gives exactly 10% of the supply.
    function test_patched_depositMintsProportionalLP() public {
        _seededPair();
        uint256 supplyBefore = pair.totalSupply();
        assertEq(supplyBefore, SEED, "seed supply");

        address lp = makeAddr("lp");
        t0.mint(lp, 100_000e18);
        t1.mint(lp, 100_000e18);
        vm.startPrank(lp);
        t0.transfer(address(pair), 100_000e18);
        t1.transfer(address(pair), 100_000e18);
        uint256 liquidity = pair.mint(lp);
        vm.stopPrank();

        assertEq(liquidity, supplyBefore / 10, "10% of supply for 10% of reserves");
        assertEq(pair.balanceOf(lp), supplyBefore / 10, "LP credited");
        (uint112 r0, uint112 r1,) = pair.getReserves();
        assertEq(r0, 1_100_000e18, "reserve0 = balance - fee");
        assertEq(r1, 1_100_000e18, "reserve1 = balance - fee");
        assertEq(pair.accruedLaunchpadFee0(), FEE, "fee0 untouched");
        assertEq(pair.accruedLaunchpadFee1(), FEE, "fee1 untouched");

        // Without the fix the same deposit would have been measured as 150,000 of each
        // and minted 15% of the supply.
    }
}

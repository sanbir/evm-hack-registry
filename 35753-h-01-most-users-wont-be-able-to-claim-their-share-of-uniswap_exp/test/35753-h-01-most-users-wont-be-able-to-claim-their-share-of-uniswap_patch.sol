// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ILOPool.claim() asks
// pool.collect() for this position's own fee share (amount0/amount1) instead of
// type(uint128).max, and pays the owner at most what was collected - the change the
// protocol's deployer shipped in the post-contest ILOPool build. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/35753-h-01-most-users-wont-be-able-to-claim-their-share-of-uniswap.sol";

// Patch verification for finding 35753 (Vultisig ILOPool.claim() collects the whole
// shared Uniswap fee pot). The control (investor2's claim reverts on the original code)
// is the PoC's own test,
// test/35753-h-01-most-users-wont-be-able-to-claim-their-share-of-uniswap_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding35753PatchTest is Test {
    address internal constant INVESTOR1 = address(0xA11CE1);
    address internal constant INVESTOR2 = address(0xA11CE2);
    address internal constant FEE_TAKER = address(0xFEE7A2);

    /// Same run, patched ILOPool: investor1's claim collects only its own 100/100, so
    /// nothing is diverted to feeTaker and the run's harm check reverts. Replaying the
    /// same claims by hand then shows investor2 can claim its 100/100.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken t0 = e.token0();
        MockToken t1 = e.token1();
        MockUniV3Pool pool = e.pool();
        ILOPool ilo = e.iloPool();

        vm.expectRevert(bytes("harm not demonstrated: feeTaker did not receive diverted fees"));
        e.run();

        // The run was rolled back: no fees generated, none diverted.
        assertEq(t0.balanceOf(FEE_TAKER), 0, "feeTaker got nothing");
        assertEq(t0.balanceOf(INVESTOR2), 0, "investor2 untouched");

        // Same sequence, step by step: 200/200 of fees, both investors claim.
        pool.generateFees(200, 200, 2048);
        (uint256 a0, uint256 a1) = ilo.claim(1);
        assertEq(a0, 100, "investor1 share token0");
        assertEq(a1, 100, "investor1 share token1");
        assertEq(pool.availableFees0(), 100, "investor2's 100 token0 left in the pool");
        assertEq(pool.availableFees1(), 100, "investor2's 100 token1 left in the pool");
        assertEq(t0.balanceOf(FEE_TAKER), 0, "nothing diverted (token0)");
        assertEq(t1.balanceOf(FEE_TAKER), 0, "nothing diverted (token1)");

        (uint256 b0, uint256 b1) = ilo.claim(2); // reverted with "ST" on the original code
        assertEq(b0, 100, "investor2 share token0");
        assertEq(b1, 100, "investor2 share token1");
        assertEq(t0.balanceOf(INVESTOR1), 100, "investor1 paid token0");
        assertEq(t1.balanceOf(INVESTOR1), 100, "investor1 paid token1");
        assertEq(t0.balanceOf(INVESTOR2), 100, "investor2 paid token0");
        assertEq(t1.balanceOf(INVESTOR2), 100, "investor2 paid token1");
        assertEq(t0.balanceOf(address(ilo)), 0, "ILOPool keeps nothing");
        assertEq(pool.availableFees0(), 0, "pot fully and fairly paid out");
        console2.log("investor2 token0 after claim", t0.balanceOf(INVESTOR2));
    }

    /// Fee claims still work in any order and over several fee rounds: each position is
    /// paid exactly its liquidity-weighted share, a repeated claim pays 0, and the pot
    /// ends empty with nothing sent to feeTaker.
    function test_patched_unequalPositionsClaimOverSeveralRounds() public {
        MockToken t0 = new MockToken();
        MockToken t1 = new MockToken();
        MockUniV3Pool pool = new MockUniV3Pool(t0, t1);
        ILOPool ilo = new ILOPool(pool, t0, t1, FEE_TAKER);
        ilo.setPosition(1, INVESTOR1, 1024); // 25%
        ilo.setPosition(2, INVESTOR2, 3072); // 75%

        pool.generateFees(400, 800, 4096);
        (uint256 a0, uint256 a1) = ilo.claim(1);
        assertEq(a0, 100, "round 1: investor1 token0");
        assertEq(a1, 200, "round 1: investor1 token1");

        (a0, a1) = ilo.claim(1); // nothing new accrued
        assertEq(a0, 0, "repeat claim pays 0 (token0)");
        assertEq(a1, 0, "repeat claim pays 0 (token1)");

        pool.generateFees(400, 400, 4096);
        (uint256 b0, uint256 b1) = ilo.claim(2); // both rounds
        assertEq(b0, 600, "investor2 token0: 300 + 300");
        assertEq(b1, 900, "investor2 token1: 600 + 300");

        (a0, a1) = ilo.claim(1); // round 2 only
        assertEq(a0, 100, "round 2: investor1 token0");
        assertEq(a1, 100, "round 2: investor1 token1");

        assertEq(t0.balanceOf(INVESTOR1), 200, "investor1 token0 total");
        assertEq(t1.balanceOf(INVESTOR1), 300, "investor1 token1 total");
        assertEq(t0.balanceOf(INVESTOR2), 600, "investor2 token0 total");
        assertEq(t1.balanceOf(INVESTOR2), 900, "investor2 token1 total");
        assertEq(t0.balanceOf(FEE_TAKER) + t1.balanceOf(FEE_TAKER), 0, "nothing to feeTaker");
        assertEq(pool.availableFees0(), 0, "token0 pot empty");
        assertEq(pool.availableFees1(), 0, "token1 pot empty");
    }
}

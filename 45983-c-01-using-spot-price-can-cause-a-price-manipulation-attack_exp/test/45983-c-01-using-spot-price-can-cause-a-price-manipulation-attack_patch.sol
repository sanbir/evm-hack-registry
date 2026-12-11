// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Oracle._sqrtPriceX96FromPoolAndInterval
// reads the pool's stored timepoint (the TWAP) instead of the globalState spot, as Peapods did in
// V3TwapKimUtilities at the fix-review commit 53ac764 (plugin getTimepoints for a non-zero interval).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, ERC20, Pool, Oracle, Lender} from
    "../patch/src/test/45983-c-01-using-spot-price-can-cause-a-price-manipulation-attack.sol";

// Patch verification for finding 45983 (Peapods V3TwapKimUtilities reads the spot price).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45983-c-01-using-spot-price-can-cause-a-price-manipulation-attack_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45983PatchTest is Test {
    uint256 constant Q96 = uint256(1) << 96;

    /// Same attack, patched oracle: the skewed spot is ignored, the lender lends the fair 8 DAI,
    /// so the exploit's own `require(got == 32 ether, "lent 32")` reverts and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 dai = e.token1();
        Lender lender = e.lender();
        assertEq(dai.balanceOf(address(lender)), 32 ether, "setup: lender holds 32 DAI");

        vm.expectRevert(bytes("lent 32"));
        e.run();

        assertEq(dai.balanceOf(address(lender)), 32 ether, "lender keeps all 32 DAI");
        assertEq(dai.balanceOf(address(e)), 0, "borrower got no DAI");
        assertEq(lender.lastLent(), 0, "no loan recorded");
        assertEq(e.token0().balanceOf(address(e)), 10 ether, "collateral not taken");
    }

    /// The same skew-then-borrow sequence, without the exploit's assertions: the patched oracle
    /// quotes the stored timepoint, so 10 TKN is valued at 10 DAI and the loan is the fair 8.
    function test_patched_skewedSpotStillLendsFairEight() public {
        (ERC20 token0, ERC20 token1, Pool pool, Oracle oracle, Lender lender) = _market(uint160(Q96), false);
        pool.skew(uint160(Q96 * 2));
        token0.approve(address(lender), 10 ether);
        uint256 got = lender.borrow(10 ether);

        assertEq(got, 8 ether, "fair 80% of 10");
        assertEq(oracle.lastSqrt(), uint160(Q96), "timepoint used, not the 2^97 spot");
        assertEq(token1.balanceOf(address(this)), 8 ether, "borrower holds 8");
        assertEq(token1.balanceOf(address(lender)), 24 ether, "lender keeps 24");
    }

    /// Honest flow: when the pool's stored timepoint really is price 4 (no same-transaction skew),
    /// the patched oracle reports it and the lender lends 32 against 10 TKN.
    function test_patched_oracleTracksStoredPrice() public {
        (ERC20 token0, ERC20 token1, , Oracle oracle, Lender lender) = _market(uint160(Q96 * 2), false);
        token0.approve(address(lender), 10 ether);
        uint256 got = lender.borrow(10 ether);

        assertEq(got, 32 ether, "80% of 10 at price 4");
        assertEq(oracle.lastSqrt(), uint160(Q96 * 2), "stored timepoint");
        assertEq(token1.balanceOf(address(this)), 32 ether, "borrower holds 32");
        assertEq(token0.balanceOf(address(lender)), 10 ether, "collateral held by the lender");
    }

    function _market(uint160 fair, bool fixedMode)
        internal
        returns (ERC20 token0, ERC20 token1, Pool pool, Oracle oracle, Lender lender)
    {
        token0 = new ERC20("TKN");
        token1 = new ERC20("DAI");
        pool = new Pool(fair);
        oracle = new Oracle(fixedMode);
        lender = new Lender(token0, token1, oracle, pool);
        token0.mint(address(this), 10 ether);
        token1.mint(address(lender), 32 ether);
    }
}

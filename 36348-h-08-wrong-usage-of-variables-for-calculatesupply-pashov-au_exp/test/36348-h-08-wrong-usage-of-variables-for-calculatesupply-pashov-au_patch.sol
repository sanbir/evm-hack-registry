// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.addLiquidity solves the
// new supply from the running supply (the balance sum on an empty pool), the fee-adjusted
// balances, and rounds up only when prevSupply == 0, as Lucidly's fixed addLiquidity does.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/36348-h-08-wrong-usage-of-variables-for-calculatesupply-pashov-au.sol";

// Patch verification for finding 36348 (Lucidly H-08, wrong _calculateSupply arguments).
// The control (the bug on the original code) is the PoC's own test,
// test/36348-h-08-wrong-usage-of-variables-for-calculatesupply-pashov-au_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding36348PatchTest is Test {
    address internal constant GENESIS = 0x3333333333333333333333333333333333333333;
    uint256 internal constant BUGGY_MINT = 200000000000000020218;
    uint256 internal constant FAIR_MINT = 179999999999999942197;

    /// Same run, patched pool: the first add on the empty pool now mints, so the pool is
    /// already live when run() tries to seed it and seed() reverts with "seeded". The whole
    /// run is rolled back. On the state the run would build (seed 100/100, then add 100/100)
    /// the depositor gets the fee-adjusted mint, not the 200 LP the buggy call mints.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LpToken lp = e.lp();
        Pool pool = e.pool();

        vm.expectRevert(bytes("seeded"));
        e.run();

        assertEq(lp.totalSupply(), 0, "run rolled back: no LP minted");
        assertEq(lp.balanceOf(address(e)), 0, "depositor holds no LP");
        assertEq(pool.supply(), 0, "pool untouched");

        // The second half of the run on a patched pool seeded the same way.
        LpToken lp2 = new LpToken();
        Pool p = new Pool(lp2);
        p.seed(100 ether, 100 ether, GENESIS);
        assertEq(p.supply(), 200000000000000020000, "same seed supply");
        uint256 fair = p.previewFair(100 ether, 100 ether);
        assertEq(fair, FAIR_MINT, "same fair preview");
        uint256 minted = p.addLiquidity(100 ether, 100 ether, address(this));
        assertEq(minted, FAIR_MINT, "depositor gets the fee-adjusted mint");
        assertLt(minted, BUGGY_MINT, "no pre-fee over-mint");
        assertEq(BUGGY_MINT - minted, 20000000000000078021, "the 20 LP excess is gone");
        assertLt(p.quoteWithdraw(minted), 100 ether, "the fee stays in the pool");
        console2.log("patched mint for 100/100", minted);
        console2.log("patched withdraw quote", p.quoteWithdraw(minted));
    }

    /// The first deposit into an empty pool works: it mints the solved supply to the
    /// depositor instead of reverting on the zero-supply check.
    function test_patched_firstAddMintsOnEmptyPool() public {
        LpToken lp = new LpToken();
        Pool p = new Pool(lp);
        uint256 first = p.addLiquidity(100 ether, 100 ether, address(this));
        assertGt(first, 0, "first add mints");
        assertEq(p.supply(), first, "supply is the first mint");
        assertEq(lp.balanceOf(address(this)), first, "depositor holds it");
        assertEq(p.b0(), 100 ether, "full deposit credited to the pool balance");
        console2.log("first add on an empty pool mints", first);

        // The first add is credited 90 + 90 after the 10 percent fee, so it solves from 180.
        assertEq(first, 180000000000000018000, "first mint solved from the fee-adjusted sum");

        // A second add on the live pool mints exactly the fee-adjusted preview.
        uint256 preview = p.previewFair(100 ether, 100 ether);
        uint256 second = p.addLiquidity(100 ether, 100 ether, address(this));
        assertEq(second, preview, "second add equals the fee-adjusted preview");
        console2.log("second add mints", second);
        assertEq(lp.totalSupply(), first + second, "LP supply tracks pool supply");
        assertEq(p.supply(), first + second, "supply");
    }
}

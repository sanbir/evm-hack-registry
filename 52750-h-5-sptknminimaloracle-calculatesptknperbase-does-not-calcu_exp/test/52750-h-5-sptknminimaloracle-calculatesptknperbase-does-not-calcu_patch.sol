// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SpOracle reads the
// Fraxlend share ratio first, prices the LP with that ratio, scales
// _basePerSpTkn18, and only then inverts, as Sherlock issue 445 recommends.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs. SpOracleFixed is left unchanged.
import "../patch/src/test/52750-h-5-sptknminimaloracle-calculatesptknperbase-does-not-calcu.sol";

// Patch verification for finding 52750 (Fraxlend convertToAssets after the LP inversion).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/52750-h-5-sptknminimaloracle-calculatesptknperbase-does-not-calcu_exp.sol.
//
// Run offline: cd 52750-h-5-sptknminimaloracle-calculatesptknperbase-does-not-calcu_exp && forge test --offline -vv
contract Finding52750PatchTest is Test {
    uint256 internal constant PATCHED_PRICE = 707106781373095048;
    uint256 internal constant PATCHED_BORROW = 53033008602982128600;

    /// Same Exploit, patched oracle: the share ratio is applied before the inversion,
    /// so lastPrice is not 2 ether. run() reverts "price" and the 150 BASE stay put.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BaseToken base = e.base();
        Lender lender = e.lender();
        SpOracle oracle = e.oracle();

        assertEq(base.balanceOf(address(lender)), 150 ether, "setup: lender funded");
        assertEq(base.balanceOf(address(e)), 0, "setup: attacker empty");

        vm.expectRevert(bytes("price"));
        e.run();

        assertEq(base.balanceOf(address(lender)), 150 ether, "lender keeps 150");
        assertEq(base.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(e.borrowed(), 0, "borrow rolled back");

        uint256 price = oracle._calculateSpTknPerBase(1 ether);
        assertEq(price, PATCHED_PRICE, "ratio before invert");
        assertTrue(price != 2 ether, "not the buggy 2 ether");
        console2.log("patched price", price);
        console2.log("lender after blocked run", base.balanceOf(address(lender)));
    }

    /// An honest borrower still gets a loan: 100 spTKN at the patched price supports
    /// 53.033 BASE at 75 percent LTV, and lastPrice is the corrected quote.
    function test_patched_honestBorrowPaysCorrectedAmount() public {
        BaseToken base = new BaseToken();
        Pair pair = new Pair();
        FraxlendPair frax = new FraxlendPair();
        SpOracle oracle = new SpOracle(pair, frax);
        Lender lender = new Lender(base, oracle);
        base.mint(address(lender), 150 ether);

        uint256 price = oracle._calculateSpTknPerBase(1 ether);
        assertEq(price, PATCHED_PRICE, "honest quote");
        assertEq(oracle.lastPrice(), PATCHED_PRICE, "lastPrice");

        uint256 paid = lender.borrow(100 ether);
        assertEq(paid, PATCHED_BORROW, "75 percent of 70.710 BASE");
        assertEq(base.balanceOf(address(this)), PATCHED_BORROW, "borrower received");
        assertEq(base.balanceOf(address(lender)), 150 ether - PATCHED_BORROW, "lender paid");
        assertTrue(paid < 150 ether, "below the buggy 150");
        console2.log("honest borrow", paid);
    }
}

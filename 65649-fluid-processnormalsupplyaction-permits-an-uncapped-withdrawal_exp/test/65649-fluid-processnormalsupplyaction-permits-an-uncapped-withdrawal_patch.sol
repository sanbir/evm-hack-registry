// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): when the withdraw branch of
// MoneyMarket.withdraw (the reproduced `_processNormalSupplyAction`) caps
// withdrawAmountRaw_ to the position's tokenRawSupply_, it now also re-derives
// supplyAmount_ (the amount LIQUIDITY.operate pays out) from the capped raw supply, as the
// Sherlock finding recommends. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/65649-fluid-processnormalsupplyaction-permits-an-uncapped-withdrawal.sol";

// Patch verification for finding 65649 (Fluid DEX v2 H-1, uncapped withdrawal).
// The control (the drain happens on the original code) is the PoC's own test,
// test/65649-fluid-processnormalsupplyaction-permits-an-uncapped-withdrawal_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65649PatchTest is Test {
    uint256 internal constant DUST_SUPPLY = 1e6;
    uint256 internal constant OTHER_LIQUIDITY = 2000e18;

    /// Same run, patched money market: the 1000e18 request is capped to the dust
    /// position's value (999996 paid for 1e6 supplied), so the reserve ends 4 wei larger
    /// than before. The exploit's own `reserveBefore - reserveAfter` bookkeeping then
    /// underflows (Panic 0x11) and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        Liquidity liquidity = e.liquidity();
        MoneyMarket mm = e.vuln();
        assertEq(token.balanceOf(address(liquidity)), OTHER_LIQUIDITY, "setup: honest reserve");

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // Rolled back: the honest depositors' reserve is intact, the attacker holds nothing.
        assertEq(token.balanceOf(address(liquidity)), OTHER_LIQUIDITY, "reserve intact");
        assertEq(token.balanceOf(address(e)), 0, "attacker drained nothing");
        assertEq(e.withdrawnByAttacker(), 0, "no payout recorded");

        // The same two calls outside the exploit's assertion: supply 1e6, ask for 1000e18.
        // The payout is capped below what was supplied; the position is emptied.
        address attacker = makeAddr("attacker");
        token.mint(attacker, DUST_SUPPLY);
        vm.startPrank(attacker);
        token.approve(address(mm), type(uint256).max);
        mm.supply(DUST_SUPPLY);
        assertEq(mm.tokenRawSupply(attacker), 999_998, "raw supply 999998, as in the finding");
        mm.withdraw(-int256(1000e18), attacker);
        vm.stopPrank();

        uint256 got = token.balanceOf(attacker);
        emit log_named_uint("requested", 1000e18);
        emit log_named_uint("paid out (patched)", got);
        assertEq(got, 999_996, "paid the capped position value, not 1000e18");
        assertLe(got, DUST_SUPPLY, "never more than supplied");
        assertEq(mm.tokenRawSupply(attacker), 0, "position emptied");
        assertEq(token.balanceOf(address(liquidity)), OTHER_LIQUIDITY + DUST_SUPPLY - got, "reserve keeps 2000e18");
    }

    /// Honest flows through the patched branch: a partial withdraw pays exactly the
    /// requested amount, an over-ask pays the position's value, and withdraw-all is unchanged.
    function test_patched_partialAndFullWithdrawStillWork() public {
        MiniToken token = new MiniToken();
        Liquidity liquidity = new Liquidity(token);
        MoneyMarket mm = new MoneyMarket(liquidity, token);
        token.mint(address(liquidity), OTHER_LIQUIDITY);

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        token.mint(alice, 100e18);
        token.mint(bob, 50e18);

        vm.startPrank(alice);
        token.approve(address(mm), type(uint256).max);
        mm.supply(100e18);
        uint256 aliceRaw = mm.tokenRawSupply(alice);
        assertEq(aliceRaw, 100e18 - 2, "raw supply rounded down");

        // Partial withdraw (not capped): exactly 40e18 paid, raw supply reduced.
        mm.withdraw(-int256(40e18), alice);
        assertEq(token.balanceOf(alice), 40e18, "partial withdraw pays the requested amount");
        assertEq(mm.tokenRawSupply(alice), aliceRaw - (40e18 + 1), "raw reduced by the rounded-up amount");

        // Over-ask: capped to what is left, never more.
        mm.withdraw(-int256(1000e18), alice);
        uint256 aliceOut = token.balanceOf(alice);
        assertLe(aliceOut, 100e18, "never more than supplied");
        assertGe(aliceOut, 100e18 - 5, "gets the rest of the position (rounding dust only)");
        assertEq(mm.tokenRawSupply(alice), 0, "position emptied");
        vm.stopPrank();

        // Withdraw-all (type(int256).min) is the untouched branch and still works.
        vm.startPrank(bob);
        token.approve(address(mm), type(uint256).max);
        mm.supply(50e18);
        mm.withdraw(type(int256).min, bob);
        vm.stopPrank();
        assertGe(token.balanceOf(bob), 50e18 - 5, "withdraw-all returns the position");
        assertLe(token.balanceOf(bob), 50e18, "withdraw-all never pays more");
        assertEq(mm.tokenRawSupply(bob), 0, "bob's position emptied");

        // Other depositors' liquidity is untouched: the reserve only lost what was supplied.
        assertGe(token.balanceOf(address(liquidity)), OTHER_LIQUIDITY, "reserve never drained");
        emit log_named_uint("alice paid out", aliceOut);
        emit log_named_uint("bob paid out", token.balanceOf(bob));
    }
}

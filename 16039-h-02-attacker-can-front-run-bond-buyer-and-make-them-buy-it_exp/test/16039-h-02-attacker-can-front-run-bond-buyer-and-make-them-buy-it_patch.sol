// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MuteBond.deposit takes a
// `min_payout` argument and reverts when the realised payout is below it, the mitigation
// Code4rena 2023-03-mute H-02 recommends. The Exploit sends the same calldata as before (it
// reaches the old deposit(uint256,address,bool) selector through IMuteBondV1, because the
// patched bond no longer has it).
import "../patch/src/test/16039-h-02-attacker-can-front-run-bond-buyer-and-make-them-buy-it.sol";

// Patch verification for finding 16039 (front-running a MuteBond buyer lowers their payout).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/16039-h-02-attacker-can-front-run-bond-buyer-and-make-them-buy-it_exp.sol, which runs
// the unmodified audited MuteBond.
//
// Run offline: forge test --offline -vv
contract Finding16039PatchTest is Test {
    address internal constant VICTIM = 0x0000000000000000000000000000000000000B0b;
    address internal attacker = address(0xA11CE);

    Exploit internal e;
    ERC20 internal mute;
    ERC20 internal lp;
    BondTreasury internal treasury;
    DMute internal dmute;
    MuteBond internal bond;

    function setUp() public {
        // Same deployment as the Playground run: the Exploit's constructor creates the real
        // MUTE / LP tokens, BondTreasury, dMute accounting and the (patched) MuteBond.
        e = new Exploit();
        mute = e.mute();
        lp = e.lp();
        treasury = e.treasury();
        dmute = e.dmute();
        bond = e.bond();
    }

    /// Wires the bond the way run() does (whitelist + treasury funding) and gives the attacker
    /// and the victim their own LP, so each party signs its own deposit.
    function _openBondForTwoBuyers() internal {
        vm.startPrank(address(e)); // the Exploit deployed the treasury and holds both supplies
        treasury.whitelistBondContract(address(bond));
        mute.transfer(address(treasury), 1_000_000 ether);
        lp.transfer(attacker, 1_000 ether);
        lp.transfer(VICTIM, 1_000 ether);
        vm.stopPrank();
        vm.prank(attacker);
        lp.approve(address(bond), type(uint256).max);
        vm.prank(VICTIM);
        lp.approve(address(bond), type(uint256).max);
    }

    /// Same attack, patched bond: the unguarded deposit(uint256,address,bool) entry point is gone,
    /// so the first front-run purchase reverts and run() is rolled back. Nothing is bought, the
    /// victim is never under-paid.
    function test_patched_exploitBlocked() public {
        vm.expectRevert(bytes(""));
        e.run();

        assertEq(dmute.GetUnderlyingTokens(VICTIM), 0, "victim was not filled at a front-run price");
        assertEq(dmute.GetUnderlyingTokens(address(e)), 0, "no front-run purchase went through");
        assertEq(bond.totalDebt(), 0, "no LP was bonded");
        assertEq(bond.totalPayoutGiven(), 0, "no MUTE was paid out");
        assertEq(bond.epochStart(), 0, "epochStart never moved");
        assertEq(e.victimPayout(), 0, "no victim payout recorded");
        assertEq(lp.balanceOf(address(e)), 1_000_000 ether, "LP payer untouched");
        assertEq(mute.balanceOf(address(treasury)), 0, "treasury funding rolled back with run()");
    }

    /// The real protection: the victim quotes 2000 MUTE for 10 LP and signs deposit() with that
    /// floor minus 1% slippage. The attacker still front-runs with twenty minimum-size purchases
    /// (passing no floor of its own), which drags bondPrice() from 200 to ~135.85 as before, but
    /// the victim's deposit now reverts instead of settling ~32% below the quote.
    function test_patched_frontRunVictimDepositRevertsBelowMinPayout() public {
        _openBondForTwoBuyers();
        bond.advance(7 days);

        uint256 quote = bond.payoutFor(10 ether);
        assertEq(bond.bondPrice(), 200 ether, "max price reached");
        assertEq(quote, 2000 ether, "victim's quote: 2000 MUTE for 10 LP");
        uint256 minPayout = quote * 99 / 100; // 1% slippage tolerance -> 1980 MUTE

        uint256 minPurchaseValue = (0.01 ether * 1e18) / bond.startPrice() + 1;
        for (uint256 i; i < 20; ++i) {
            vm.prank(attacker);
            bond.deposit(minPurchaseValue, attacker, false, 0);
        }
        uint256 frontRunPrice = bond.bondPrice();
        uint256 frontRunPayout = bond.payoutFor(10 ether);
        emit log_named_uint("price after 20 front-run buys", frontRunPrice);
        emit log_named_uint("payout the victim would get  ", frontRunPayout);
        emit log_named_uint("victim's min_payout          ", minPayout);
        assertLe(frontRunPrice * 100, 200 ether * 70, "the front-run still moves the price (design)");
        assertLt(frontRunPayout, minPayout, "front-run pushes the payout below the victim's floor");

        uint256 victimLpBefore = lp.balanceOf(VICTIM);
        vm.prank(VICTIM);
        vm.expectRevert(bytes("Bond payout below minimum"));
        bond.deposit(10 ether, VICTIM, false, minPayout);

        assertEq(lp.balanceOf(VICTIM), victimLpBefore, "victim keeps its 10 LP");
        assertEq(dmute.GetUnderlyingTokens(VICTIM), 0, "victim was not filled at the front-run price");
    }

    /// Honest use still works: a buyer passing its fresh quote as min_payout gets exactly that
    /// payout, locked in dMute, and the next buyer can do the same at the (5%-adjusted) new quote.
    function test_patched_depositWithMinPayoutStillWorks() public {
        _openBondForTwoBuyers();
        bond.advance(7 days);

        uint256 quote = bond.payoutFor(10 ether);
        vm.prank(VICTIM);
        uint256 got = bond.deposit(10 ether, VICTIM, false, quote);
        assertEq(got, 2000 ether, "full 2000 MUTE payout at the max price");
        assertEq(dmute.GetUnderlyingTokens(VICTIM), 2000 ether, "payout locked to the buyer in dMute");
        assertEq(lp.balanceOf(address(treasury)), 10 ether, "treasury received the 10 LP");
        emit log_named_uint("first buyer payout ", got);

        uint256 quote2 = bond.payoutFor(10 ether);
        vm.prank(attacker);
        uint256 got2 = bond.deposit(10 ether, attacker, false, quote2);
        assertEq(got2, quote2, "second buyer gets its own fresh quote");
        assertLt(got2, got, "the demand adjustment still lowers the next price");
        assertEq(bond.totalPayoutGiven(), got + got2, "payout accounting");
        emit log_named_uint("second buyer payout", got2);
    }
}

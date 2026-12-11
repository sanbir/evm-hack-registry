// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): every StakingManager reports
// its stakes and claims to a global ledger on the shared ValidatorManager
// (recordStake / recordClaim, as Kinetiq's StakingAccountant does), and getExchangeRatio
// reads the GLOBAL totalStaked / totalClaimed from it. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58616-h-08-exchange-rate-calculation-is-incorrect-pashov-audit-gro.sol";

// Patch verification for finding 58616 (Kinetiq H-08, exchange rate mixes local stake
// with global PnL). The control (wrong, diverging rates on the original code) is the PoC's
// own test, test/58616-h-08-exchange-rate-calculation-is-incorrect-pashov-audit-gro_exp.sol.
//
// Run offline: forge test --offline -vv
contract KinetiqExchangeRatePatchTest is Test {
    /// Same run, patched managers: both report the true 1.1 rate, so the exploit's check
    /// that SM1 quotes the broken 0.35 fails. Re-running the same deposits on the same
    /// contracts, a 50 kHYPE redemption through SM1 pays the fair 55 HYPE, not 17.5.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StakingManager sm1 = e.sm1();
        StakingManager sm2 = e.sm2();
        KHYPE k = e.kHYPE();
        User userA = e.userA();
        User userB = e.userB();

        vm.expectRevert(bytes("sm1 ratio"));
        e.run{value: 220 ether}();

        // The run was rolled back: no stake, no supply, no recorded harm.
        assertEq(k.totalSupply(), 0, "rolled back");
        assertEq(e.arbProfit(), 0, "no shortfall recorded");

        // The same state the exploit builds: 50 on SM1, 150 on SM2, 20 rewards.
        userA.doStake{value: 50 ether}(sm1);
        userB.doStake{value: 150 ether}(sm2);
        e.vm().reportReward(20 ether);
        sm1.seedLiquidity{value: 5 ether}(); // the 20 rewards back the payouts

        assertEq(sm1.getExchangeRatio(), 1.1e18, "SM1 quotes the true rate");
        assertEq(sm2.getExchangeRatio(), 1.1e18, "SM2 agrees");
        assertEq(sm1.kHYPEToHYPE(50 ether), 55 ether, "fair quote, not 17.5");

        // UserA actually redeems through SM1 and receives the fair 55 HYPE.
        userA.doWithdraw(sm1, 50 ether);
        assertEq(address(userA).balance, 55 ether, "userA paid in full");
        assertEq(k.balanceOf(address(userA)), 0, "kHYPE burned");
        console2.log("patched SM1 ratio / userA payout");
        console2.log(sm1.getExchangeRatio());
        console2.log(address(userA).balance);
    }

    /// Honest multi-manager flow: stakes and claims through either manager keep one rate,
    /// equal to global NAV / global supply, before and after rewards and redemptions.
    function test_patched_managersShareOneRate() public {
        KHYPE k = new KHYPE();
        ValidatorManager v = new ValidatorManager();
        StakingManager sm1 = new StakingManager(k, v);
        StakingManager sm2 = new StakingManager(k, v);
        User a = new User();
        User b = new User();

        a.doStake{value: 100 ether}(sm1);
        b.doStake{value: 100 ether}(sm2);
        assertEq(v.totalStaked(), 200 ether, "global stake");
        assertEq(sm1.totalStaked(), 100 ether, "local stake still tracked");
        assertEq(sm1.getExchangeRatio(), 1e18, "1:1 before rewards");
        assertEq(sm2.getExchangeRatio(), 1e18, "1:1 on SM2 too");

        // The finding's own scenario: 100 + 100 staked, 20 rewards -> 1.1 everywhere.
        v.reportReward(20 ether);
        assertEq(sm1.getExchangeRatio(), 1.1e18, "SM1 1.1");
        assertEq(sm2.getExchangeRatio(), 1.1e18, "SM2 1.1");

        // Rewards arrive as HYPE in the managers.
        sm1.seedLiquidity{value: 10 ether}();
        sm2.seedLiquidity{value: 10 ether}();

        // B redeems 40 kHYPE through SM2: paid 44, and the rate stays 1.1 on both managers.
        b.doWithdraw(sm2, 40 ether);
        assertEq(address(b).balance, 44 ether, "B paid 40 * 1.1");
        assertEq(v.totalClaimed(), 44 ether, "global claim recorded");
        assertEq(sm2.totalClaimed(), 44 ether, "local claim still tracked");
        assertEq(sm1.getExchangeRatio(), 1.1e18, "SM1 unchanged by an SM2 claim");
        assertEq(sm2.getExchangeRatio(), 1.1e18, "SM2 unchanged by its own claim");

        // A redeems everything through SM1 at the same rate.
        a.doWithdraw(sm1, 100 ether);
        assertEq(address(a).balance, 110 ether, "A paid 100 * 1.1");
        assertEq(k.totalSupply(), 60 ether, "B's remaining 60 kHYPE");
        assertEq(sm2.kHYPEToHYPE(60 ether), 66 ether, "B's remainder still worth 1.1 each");
    }

    receive() external payable {}
}

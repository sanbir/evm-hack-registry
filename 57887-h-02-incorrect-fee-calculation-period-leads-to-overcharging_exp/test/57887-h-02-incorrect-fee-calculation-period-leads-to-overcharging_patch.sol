// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FundContract.deposit starts the
// management and performance fee clocks at the first deposit (when the fund is empty), as the
// Shieldify recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import {Exploit, FundContract, MockToken} from
    "../patch/src/test/57887-h-02-incorrect-fee-calculation-period-leads-to-overcharging.sol";

// Patch verification for finding 57887 (Harmonix FundContract: the fee period starts at setup).
// The control (the 31 day charge on the original code) is the PoC's own test,
// test/57887-h-02-incorrect-fee-calculation-period-leads-to-overcharging_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57887PatchTest is Test {
    address internal constant FEE = 0x0000000000000000000000000000000000000B0b;
    uint256 internal constant NOW = 1_700_000_000;
    uint256 internal constant NAV = 1000 ether;
    uint256 internal constant CHARGED = 84931528320000000000;
    uint256 internal constant FAIR = 2739726720000000000;

    /// Same run, patched fund: the deposit restarts the fee clock, so the harvest bills
    /// 1 day, not 31. The exploit's check that the billed period is 31 days reverts and
    /// nothing is paid out.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        FundContract fund = e.fund();

        vm.expectRevert(bytes("period is not 31 days"));
        e.run();

        // The run was rolled back: the fee receiver got nothing.
        assertEq(token.balanceOf(FEE), 0, "no fee paid");
        assertEq(fund.charged(), 0, "nothing charged");

        // The same sequence on the patched fund, step by step: the fee is the fair 1 day fee.
        fund.setupVaultSetting(NOW - 31 days, 100, FEE);
        fund.deposit(NAV, NOW - 1 days);
        assertEq(fund.lastHarvestManagementFeeTime(), NOW - 1 days, "management clock = deposit time");
        assertEq(fund.lastHarvestPerformanceFeeTime(), NOW - 1 days, "performance clock = deposit time");
        uint256 paid = fund.harvest(NOW);
        assertEq(fund.chargedPeriod(), 1 days, "billed 1 day");
        assertEq(paid, FAIR, "fair 1 day fee");
        assertEq(paid, fund.fairFee(NOW), "matches fairFee");
        assertEq(token.balanceOf(FEE), FAIR, "receiver got the fair fee");
        assertLt(paid, CHARGED, "not the 31 day charge");
        console2.log("patched fee (1 day)");
        console2.log(paid);
    }

    /// The patched fund still charges management fees normally: a deposit made right at
    /// setup is billed the full period, and a later top-up (fund not empty) does not
    /// restart the clock.
    function test_patched_managementFeeStillAccrues() public {
        MockToken token = new MockToken();
        FundContract fund = new FundContract(address(token));

        fund.setupVaultSetting(NOW - 31 days, 100, FEE);
        fund.deposit(NAV, NOW - 31 days);
        // A second deposit while funds are in the fund keeps the first-deposit clock.
        fund.deposit(NAV, NOW - 10 days);
        assertEq(fund.lastHarvestManagementFeeTime(), NOW - 31 days, "clock not moved by a top-up");

        uint256 paid = fund.harvest(NOW);
        assertEq(fund.chargedPeriod(), 31 days, "funds were managed for 31 days");
        assertEq(paid, CHARGED, "31 day fee when the funds were there for 31 days");
        assertEq(token.balanceOf(FEE), CHARGED, "receiver paid");

        // With no deposit there is nothing to charge.
        FundContract empty = new FundContract(address(token));
        empty.setupVaultSetting(NOW - 31 days, 100, FEE);
        assertEq(empty._calculateManagementFeeAmount(NOW, 0), 0, "empty fund pays no fee");
    }
}

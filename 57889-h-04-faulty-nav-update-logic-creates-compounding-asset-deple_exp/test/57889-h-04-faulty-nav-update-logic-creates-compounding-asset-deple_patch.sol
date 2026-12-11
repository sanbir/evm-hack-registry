// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FundContract._updateVaultState
// lowers nav by withdrawAmount only, because the management fee is already inside it, and
// withdraw() no longer transfers that fee out on top of the gross. This matches Harmonix's
// shipped fundContract.sol. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/57889-h-04-faulty-nav-update-logic-creates-compounding-asset-deple.sol";

// Patch verification for finding 57889 (Harmonix NAV subtracts the fee twice).
// The control (the double count happens on the original code) is the PoC's own test,
// test/57889-h-04-faulty-nav-update-logic-creates-compounding-asset-deple_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57889PatchTest is Test {
    address internal constant FEE = 0x0000000000000000000000000000000000000B0b;

    /// Same run, patched fund: NAV drops by the gross 1000 only and the 100 fee does not
    /// leave a second time, so the exploit's check that the drop is 1100 fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        FundContract fund = e.fund();
        MockToken token = e.token();

        vm.expectRevert(bytes("drop is not 1100"));
        e.run();

        // The run was rolled back: nothing minted, nothing paid out.
        assertEq(fund.nav(), 0, "run rolled back");
        assertEq(token.balanceOf(FEE), 0, "fee receiver got nothing");

        // The same steps outside the exploit's checks: NAV and assets both end at the fair 9000.
        fund.fundNav(10000 ether);
        uint256 paid = fund.withdraw(1000 ether);
        assertEq(paid, 1000 ether, "gross paid once");
        assertEq(fund.lastFee(), 100 ether, "fee still computed from the gross");
        assertEq(fund.navDrop(), 1000 ether, "NAV drops by the gross only");
        assertEq(fund.nav(), 9000 ether, "fair NAV");
        assertEq(token.balanceOf(address(fund)), 9000 ether, "vault keeps the 100");
        assertEq(token.balanceOf(FEE), 0, "fee not pulled a second time");
        assertEq(fund.nav(), token.balanceOf(address(fund)), "NAV matches assets");
        console2.log("patched nav after a 1000 withdrawal");
        console2.log(fund.nav());
    }

    /// Repeated withdrawals keep NAV equal to the assets held, so no hole compounds, and a
    /// full exit empties both to zero.
    function test_patched_repeatedWithdrawalsKeepNavEqualToAssets() public {
        MockToken token = new MockToken();
        FundContract fund = new FundContract(address(token), FEE);
        fund.fundNav(10000 ether);

        uint256 received;
        for (uint256 i = 0; i < 5; i++) {
            received += fund.withdraw(1000 ether);
            assertEq(fund.nav(), token.balanceOf(address(fund)), "NAV == assets after each withdrawal");
        }
        assertEq(fund.nav(), 5000 ether, "five 1000 withdrawals take 5000");
        assertEq(received, 5000 ether, "users received 5000");
        assertEq(token.balanceOf(address(this)), 5000 ether, "paid to the withdrawer");

        fund.withdraw(5000 ether);
        assertEq(fund.nav(), 0, "full exit");
        assertEq(token.balanceOf(address(fund)), 0, "vault empty, nothing left over or missing");
        assertEq(token.balanceOf(FEE), 0, "no second fee transfer");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LenderGroup._getAmountOwedForBid
// returns principal minus repaidPrincipal, matching Teller's PR #85 (remaining unpaid
// principal via calculateAmountOwed). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/44215-h-3-using-original-principal-amount-as-due-amount-inside-liq.sol";

// Patch verification for finding 44215 (liquidation books original principal as still due).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44215-h-3-using-original-principal-amount-as-due-amount-inside-liq_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding44215PatchTest is Test {
    /// Same Exploit, patched group: remaining principal is 20, so repaid ends at 100
    /// and borrow no longer underflows. The exploit's require(borrowReverted) reverts
    /// and the run is rolled back; the group never traps 80.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LenderGroup group = e.group();
        MockToken token = e.token();

        vm.expectRevert(bytes("borrow did not underflow"));
        e.run();

        // The run was rolled back: no loan booked, nothing trapped in the group.
        assertEq(token.balanceOf(address(group)), 0, "nothing trapped");
        assertEq(group.totalPrincipalTokensRepaid(), 0, "no double count");
        assertEq(group.totalPrincipalTokensLended(), 0, "loan not left open");
        assertEq(group.tokenDifferenceFromLiquidations(), 0, "no shortfall booked");

        console2.log("group balance after blocked run", token.balanceOf(address(group)));
        console2.log("repaid after blocked run", group.totalPrincipalTokensRepaid());
    }

    /// The same repay-then-liquidate path on the patched group: remaining 20 is booked,
    /// all 130 is withdrawable, leftover is 0, and a new borrow view no longer underflows.
    function test_patched_partialRepayLiquidationReleasesAll() public {
        MockToken token = new MockToken();
        LenderGroup g = new LenderGroup(token);
        token.mint(address(this), 130e18);
        token.approve(address(g), type(uint256).max);

        g.openLoan(1, 100e18);
        g.repayLoanCallback(1, 80e18);
        g.liquidateDefaultedLoanWithIncentive(1, 50e18);

        assertEq(g.totalPrincipalTokensRepaid(), 100e18, "repaid is original principal");
        assertEq(g.tokenDifferenceFromLiquidations(), 30e18, "difference is 50-20");
        assertEq(g.availableToWithdraw(), 130e18, "all 130 withdrawable");
        assertEq(g.getPrincipalAmountAvailableToBorrow(), 0, "borrow view does not underflow");

        uint256 pay = g.withdraw();
        assertEq(pay, 130e18, "withdraw pays 130");
        assertEq(token.balanceOf(address(g)), 0, "nothing left in the group");
        assertEq(token.balanceOf(address(this)), 130e18, "lender received 130");

        console2.log("patched availableToWithdraw", uint256(130e18));
        console2.log("patched leftover", token.balanceOf(address(g)));
        console2.log("patched repaid", g.totalPrincipalTokensRepaid());
    }

    /// A loan with no partial repayment still liquidates: remaining equals original
    /// principal, so the difference is settlement minus 100 and repaid ends at 100.
    function test_patched_unpaidLoanLiquidationStillWorks() public {
        MockToken token = new MockToken();
        LenderGroup g = new LenderGroup(token);
        token.mint(address(this), 50e18);
        token.approve(address(g), type(uint256).max);

        g.openLoan(1, 100e18);
        g.liquidateDefaultedLoanWithIncentive(1, 50e18);

        assertEq(g.totalPrincipalTokensRepaid(), 100e18, "full principal booked once");
        assertEq(g.tokenDifferenceFromLiquidations(), -50e18, "shortfall is 50-100");
        assertEq(g.availableToWithdraw(), 50e18, "withdrawable is the 50 held");
        assertEq(g.getPrincipalAmountAvailableToBorrow(), 0, "no outstanding principal");
        assertEq(g.withdraw(), 50e18, "withdraw pays the settlement");
        assertEq(token.balanceOf(address(g)), 0, "group emptied");
    }
}

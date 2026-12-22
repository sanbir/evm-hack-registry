// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DebtToken.borrow() stores the
// borrow as scaled principal (amount / index), so totalSupply() applies the index once.
// Everything else is the vulnerable file, including the Exploit and the attack it runs.
import {DebtToken, DebtTokenFixed, Exploit} from
    "../patch/src/test/66500-c-03-incorrect-debttoken-scaling-inflates-totals-miscalculat.sol";

// Patch verification for finding 66500 (Regnum DebtToken applies the borrow index twice).
// The control (the bug on the original code) is the PoC's own test,
// test/66500-c-03-incorrect-debttoken-scaling-inflates-totals-miscalculat_exp.sol.
//
// Run offline: forge test -vv
contract Finding66500PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched DebtToken: the second borrow is stored as 50 of principal, so
    /// totalSupply reports 300, the Exploit's `require(reported == 400)` fails and nothing
    /// is minted to the over-debt probe.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("reports 400"));
        e.run();

        // The revert rolled the whole run back: no DebtToken, no over-debt marker.
        assertEq(address(e.debt()), address(0), "no debt token left behind");
        assertEq(address(e.marker()), address(0), "no over-debt marker minted");

        // The same sequence outside the Exploit shows what the patched token reports.
        DebtToken debt = new DebtToken();
        debt.borrow(100 ether);
        debt.setIndex(2 ether);
        debt.borrow(100 ether);
        uint256 reported = debt.totalSupply();
        emit log_named_decimal_uint("patched totalSupply", reported, 18);
        assertEq(reported, 300 ether, "200 of grown debt plus the new 100");
        assertEq(debt.raw(), 150 ether, "scaled principal: 100 + 100/2");
    }

    /// The patched token still tracks debt: it grows with the index, a borrow at index 1
    /// is unchanged, and it matches the finding's scaled reference on a longer sequence.
    function test_patched_debtGrowsWithIndexAndMatchesScaledReference() public {
        DebtToken debt = new DebtToken();
        DebtTokenFixed ref = new DebtTokenFixed();

        debt.borrow(100 ether);
        ref.borrow(100 ether);
        assertEq(debt.totalSupply(), 100 ether, "borrow at index 1 is stored as is");

        debt.setIndex(2 ether);
        ref.setIndex(2 ether);
        assertEq(debt.totalSupply(), 200 ether, "existing debt doubles with the index");

        debt.borrow(100 ether);
        ref.borrow(100 ether);
        debt.setIndex(3 ether);
        ref.setIndex(3 ether);
        debt.borrow(30 ether);
        ref.borrow(30 ether);

        // 150 scaled at index 2, plus 10 scaled at index 3: 160 * 3 = 480.
        assertEq(debt.raw(), 160 ether, "scaled principal");
        assertEq(debt.totalSupply(), 480 ether, "300 grown by 3/2, plus the new 30");
        assertEq(debt.totalSupply(), ref.totalSupply(), "matches the scaled reference");
        assertEq(debt.borrows(), 3, "three borrows counted");
    }
}

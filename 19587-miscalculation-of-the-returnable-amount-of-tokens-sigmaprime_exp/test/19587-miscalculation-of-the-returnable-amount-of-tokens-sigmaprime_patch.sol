// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched Vesting.stopVesting subtracts amountVested (_balanceOf), the formula
// Sushi shipped in furo PR 17 for Sigma Prime SSAF-04. Exploit and VestingFixed
// are unchanged from the vulnerable file.
import {Exploit, MockToken, Vesting} from "../patch/src/test/19587-miscalculation-of-the-returnable-amount-of-tokens-sigmaprime.sol";

// The control (the overpayment happens on the original code) is the PoC's own
// test, test/19587-miscalculation-of-the-returnable-amount-of-tokens-sigmaprime_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19587PatchTest is Test {
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("returned the claimed 1000"));
        e.run();

        assertEq(e.token().balanceOf(address(e.sink())), 0, "sink empty");
        assertEq(e.token().balanceOf(address(e.vesting())), 0, "mint rolled back");
        assertEq(e.token().balanceOf(address(e)), 0, "owner paid nothing");
        assertEq(e.vesting().returnAmountPaid(), 0, "no return recorded");

        // Same inputs the run builds, without the require that demands the bug:
        // a finished, fully claimed vest returns 0 and leaves the next 1000.
        e.vesting().open(address(this), 1_000 ether);
        e.token().mint(address(e.vesting()), 1_000 ether);
        e.vesting().stopVesting();
        assertEq(e.vesting().returnAmountPaid(), 0, "return is 0");
        assertEq(e.token().balanceOf(address(this)), 0, "owner paid 0");
        assertEq(e.token().balanceOf(address(e.vesting())), 1_000 ether, "next vest kept");
        console2.log("patched returnAmountPaid");
        console2.log(e.vesting().returnAmountPaid());
        console2.log("patched vesting balance");
        console2.log(e.token().balanceOf(address(e.vesting())));
    }

    /// A schedule that has not ended still returns exactly the unvested total,
    /// and a finished schedule returns 0 whether the recipient claimed all of it
    /// or only 250.
    function test_patched_stopVestingReturnsOnlyUnvested() public {
        MockToken token = new MockToken();
        Vesting vesting = new Vesting(address(token));
        address owner = address(0xB0B);

        vm.warp(1_000);
        vesting.open(owner, 0);
        token.mint(address(vesting), 2_000 ether);
        vm.warp(999);
        vesting.stopVesting();
        assertEq(vesting.returnAmountPaid(), 1_000 ether, "unvested schedule returned");
        assertEq(token.balanceOf(owner), 1_000 ether, "owner received the schedule");
        assertEq(token.balanceOf(address(vesting)), 1_000 ether, "surplus stays");

        MockToken finished = new MockToken();
        Vesting done = new Vesting(address(finished));
        vm.warp(2_000);
        done.open(owner, 1_000 ether);
        finished.mint(address(done), 1_000 ether);
        done.stopVesting();
        assertEq(done.returnAmountPaid(), 0, "fully claimed returns 0");
        assertEq(finished.balanceOf(owner), 0, "claimed owner paid 0");
        assertEq(finished.balanceOf(address(done)), 1_000 ether, "claimed balance kept");

        MockToken claimedToken = new MockToken();
        Vesting claimedSome = new Vesting(address(claimedToken));
        claimedSome.open(owner, 250 ether);
        claimedToken.mint(address(claimedSome), 1_000 ether);
        claimedSome.stopVesting();
        assertEq(claimedSome.returnAmountPaid(), 0, "claimed 250 is not returned");
        assertEq(claimedToken.balanceOf(owner), 0, "partial owner paid 0");
        assertEq(claimedToken.balanceOf(address(claimedSome)), 1_000 ether, "partial balance kept");

        console2.log("unvested return");
        console2.log(vesting.returnAmountPaid());
        console2.log("finished return");
        console2.log(done.returnAmountPaid());
        console2.log("claimed-250 return");
        console2.log(claimedSome.returnAmountPaid());
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): IERC20Mint.mint no longer
// declares `returns (bool)`, matching XyroToken.mint, as Xyro shipped in
// xyro-io/smart-contracts PR #26. Everything else is the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/45669-withdrawrakeback-function-will-always-be-failed-zokyo-none-x.sol";

// Patch verification for finding 45669 (Treasury.withdrawRakeback always reverts).
// The control (the claim reverts on the original code) is the PoC's own test,
// test/45669-withdrawrakeback-function-will-always-be-failed-zokyo-none-x_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45669PatchTest is Test {
    /// Same run, patched treasury: withdrawRakeback(1000 XYRO) now succeeds, so the run's
    /// check that the claim reverted fails. Then the earner claims its 1000 XYRO for real.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        XyroToken token = e.token();
        Treasury treasury = e.treasury();

        vm.expectRevert(bytes("withdraw did not revert"));
        e.run();

        // The run was rolled back as a whole: nothing credited, nothing minted.
        assertEq(treasury.earnedRakeback(address(e)), 0, "run rolled back");
        assertEq(token.balanceOf(address(e)), 0, "run rolled back");

        // The same claim the run makes now pays: credit 1000 XYRO, withdraw all of it.
        treasury.credit(address(e), 1000 ether);
        vm.prank(address(e));
        treasury.withdrawRakeback(1000 ether);
        assertEq(token.balanceOf(address(e)), 1000 ether, "earner receives 1000 XYRO");
        assertEq(treasury.earnedRakeback(address(e)), 0, "claim debited");
        console2.log("XYRO received by the earner");
        console2.log(token.balanceOf(address(e)));
    }

    /// The patched treasury still enforces the earned balance: partial claims mint exactly
    /// what is debited, and a claim above the remaining balance reverts.
    function test_patched_partialClaimsAndLimitStillWork() public {
        XyroToken token = new XyroToken();
        Treasury treasury = new Treasury(token);
        address user = address(0xBEEF);
        treasury.credit(user, 1000 ether);

        vm.prank(user);
        treasury.withdrawRakeback(400 ether);
        assertEq(token.balanceOf(user), 400 ether, "first claim");
        assertEq(treasury.earnedRakeback(user), 600 ether, "remaining");

        vm.prank(user);
        vm.expectRevert(bytes("Amount is greated than earned rakeback"));
        treasury.withdrawRakeback(601 ether);

        vm.prank(user);
        treasury.withdrawRakeback(600 ether);
        assertEq(token.balanceOf(user), 1000 ether, "total claimed");
        assertEq(treasury.earnedRakeback(user), 0, "fully claimed");

        // Another address with no earned rakeback cannot mint anything.
        vm.prank(address(0xCAFE));
        vm.expectRevert(bytes("Amount is greated than earned rakeback"));
        treasury.withdrawRakeback(1);
    }
}

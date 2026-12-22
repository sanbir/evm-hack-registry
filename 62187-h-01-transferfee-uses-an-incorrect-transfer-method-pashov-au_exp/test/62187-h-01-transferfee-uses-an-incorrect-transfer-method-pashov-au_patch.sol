// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TheCounter.transferFee sends
// the contract's own tokens with safeTransfer instead of safeTransferFrom(address(this), ...),
// as the Pashov Audit Group recommendation asks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/62187-h-01-transferfee-uses-an-incorrect-transfer-method-pashov-au.sol";

// Patch verification for finding 62187 (TheCounter.transferFee uses safeTransferFrom).
// The control (fees stuck on the original code) is the PoC's own test,
// test/62187-h-01-transferfee-uses-an-incorrect-transfer-method-pashov-au_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62187PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant FEE = 100e18;

    /// Same run, patched TheCounter: transferFee() succeeds, so the run's check that the
    /// withdrawal reverts fails and nothing is marked as stuck.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken token = e.token();
        TheCounter vuln = e.vuln();

        vm.expectRevert(bytes("transferFee unexpectedly succeeded"));
        e.run();

        // The run was rolled back: no stuck fee recorded at the sink.
        assertEq(token.balanceOf(SINK), 0, "nothing marked stuck");
        assertFalse(e.transferFeeReverts(), "flag not set");
        assertEq(e.stuckFee(), 0, "no stuck fee recorded");

        // The same state the run builds (100e18 of fees in TheCounter), withdrawn by
        // its admin (the Exploit contract): the fees leave the contract.
        token.mint(address(vuln), FEE);
        vuln.accrueFee(FEE);
        vm.prank(address(e));
        vuln.transferFee();
        assertEq(token.balanceOf(address(e)), FEE, "admin received the 100e18 fee");
        assertEq(token.balanceOf(address(vuln)), 0, "no fee left stuck");
        assertEq(vuln.accumulatedFee(), 0, "accumulator cleared");
        console2.log("patched: admin collected fee");
        console2.log(token.balanceOf(address(e)));
    }

    /// The patched withdrawal keeps its access control, pays exactly the accrued fee, and
    /// leaves non-fee tokens in the contract.
    function test_patched_transferFeePaysAdmin() public {
        address admin = makeAddr("admin");
        address stranger = makeAddr("stranger");
        MiniToken token = new MiniToken();
        TheCounter counter = new TheCounter(IERC20(address(token)), admin);

        // 150e18 held by the contract, of which 40e18 is accrued fee.
        token.mint(address(counter), 150e18);
        counter.accrueFee(40e18);

        vm.prank(stranger);
        vm.expectRevert(bytes("AccessControl: missing role"));
        counter.transferFee();

        vm.prank(admin);
        counter.transferFee();
        assertEq(token.balanceOf(admin), 40e18, "admin paid the accrued fee");
        assertEq(token.balanceOf(address(counter)), 110e18, "the rest stays");
        assertEq(counter.accumulatedFee(), 0, "accumulator cleared");
        assertEq(token.allowance(address(counter), address(counter)), 0, "no self-allowance needed");

        // A second withdrawal with nothing accrued pays nothing.
        vm.prank(admin);
        counter.transferFee();
        assertEq(token.balanceOf(admin), 40e18, "no double pay");
        assertEq(token.balanceOf(address(counter)), 110e18, "balance unchanged");
    }
}

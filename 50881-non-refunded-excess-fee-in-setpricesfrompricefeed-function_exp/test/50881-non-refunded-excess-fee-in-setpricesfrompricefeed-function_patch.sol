// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): setPricesFromPriceFeeds
// refunds msg.value - updateFee to msg.sender, the fix NLX shipped in commit a2f22a08.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and
// the overpay it runs.
import "../patch/src/test/50881-non-refunded-excess-fee-in-setpricesfrompricefeed-function.sol";

// Patch verification for finding 50881 (non-refunded excess fee in _setPricesFromPriceFeeds).
// The control (the overpay stays trapped on the original code) is the PoC's own test,
// test/50881-non-refunded-excess-fee-in-setpricesfrompricefeed-function_exp.sol.
//
// Run offline: forge test --offline -vv
contract ExcessFeeRefundPatchTest is Test {
    /// Same overpay, patched oracle: the 0.01 ETH surplus is refunded, so the exploit's
    /// own require that the caller lost the full 0.02 ETH reverts and nothing is trapped.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), e.SENT());

        vm.expectRevert(bytes("caller should lose full SENT (no refund)"));
        e.run();

        assertEq(address(e.oracle()).balance, 0, "oracle trapped nothing");
        assertEq(address(e.pyth()).balance, 0, "pyth update rolled back");
        assertEq(address(e).balance, e.SENT(), "caller kept the overpay");
        console2.log("patched oracle balance", address(e.oracle()).balance);
        console2.log("patched caller balance", address(e).balance);
    }

    /// Honest overpay: the caller pays only the 0.01 ETH fee and receives the 0.01 ETH surplus.
    function test_patched_overpayRefundsExcess() public {
        MockPyth pyth = new MockPyth();
        OracleModule oracle = new OracleModule(pyth);

        address caller = makeAddr("caller");
        uint256 sent = 0.02 ether;
        uint256 fee = 0.01 ether;
        vm.deal(caller, sent);

        address[] memory tokens = new address[](0);
        bytes[] memory data = new bytes[](0);

        uint256 before = caller.balance;
        vm.prank(caller);
        oracle.setPricesFromPriceFeeds{value: sent}(tokens, data);

        assertEq(before - caller.balance, fee, "caller paid only the fee");
        assertEq(caller.balance, sent - fee, "excess returned");
        assertEq(address(oracle).balance, 0, "oracle holds no surplus");
        assertEq(address(pyth).balance, fee, "fee forwarded to pyth");
        assertEq(pyth.updateCount(), 1, "price feeds updated");
        console2.log("overpay caller paid", before - caller.balance);
        console2.log("overpay oracle balance", address(oracle).balance);
    }

    /// Exact fee still works: no refund is due, Pyth receives the fee, the oracle keeps 0.
    function test_patched_exactFeeStillUpdates() public {
        MockPyth pyth = new MockPyth();
        OracleModule oracle = new OracleModule(pyth);

        address caller = makeAddr("exact");
        uint256 fee = 0.01 ether;
        vm.deal(caller, fee);

        address[] memory tokens = new address[](0);
        bytes[] memory data = new bytes[](0);

        vm.prank(caller);
        oracle.setPricesFromPriceFeeds{value: fee}(tokens, data);

        assertEq(caller.balance, 0, "exact fee spent");
        assertEq(address(oracle).balance, 0, "oracle holds nothing");
        assertEq(address(pyth).balance, fee, "pyth holds the fee");
        assertEq(pyth.updateCount(), 1, "price feeds updated");
    }
}

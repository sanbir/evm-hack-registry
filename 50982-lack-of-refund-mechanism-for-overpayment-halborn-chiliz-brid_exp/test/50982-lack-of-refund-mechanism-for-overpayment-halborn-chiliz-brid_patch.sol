// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Bridge.deposit forwards
// msg.value - FEE as call value on handler.deposit, and ERC20Handler.deposit refunds
// that native value to the depositer. This is the pair Chiliz shipped (handler refund
// in commit 369bb8ba; live Bridge.deposit uses deposit{value: msg.value - _fee}).
// Everything else is byte-for-byte the vulnerable file, including BridgeFixed, Exploit,
// and the overpay run() performs.
import "../patch/src/test/50982-lack-of-refund-mechanism-for-overpayment-halborn-chiliz-brid.sol";

// Patch verification for finding 50982 (no refund of native overpayment on ERC20 deposit).
// The control (the 4 ether overpay stays locked on the original code) is the PoC's own
// test, test/50982-lack-of-refund-mechanism-for-overpayment-halborn-chiliz-brid_exp.sol.
//
// Run offline: forge test --offline -vv
contract OverpayRefundPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    receive() external payable {}

    /// Same 5 ether deposit, patched Bridge + handler: the 4 ether excess is refunded
    /// to the caller, so nothing is locked on the handler and the marker mints 0.
    function test_patched_exploitBlocked() public {
        vm.deal(address(this), 5 ether);
        Exploit exp = new Exploit();
        exp.run{value: 5 ether}();

        assertEq(address(exp.handler()).balance, 0, "handler keeps no overpay");
        assertEq(address(exp.bridge()).balance, 1 ether, "bridge kept only the fee");
        assertEq(exp.locked(), 0, "no locked native value");
        assertEq(exp.marker().balanceOf(SINK), 0, "marker shows 0 stuck");
        assertEq(address(exp).balance, 4 ether, "4 ether refunded to the caller");
        console2.log("patched handler balance", address(exp.handler()).balance);
        console2.log("patched caller balance", address(exp).balance);
        console2.log("patched marker", exp.marker().balanceOf(SINK));
    }

    /// Honest overpay: a 5 ether deposit against the 1 ether fee returns 4 ether.
    function test_patched_overpayRefundsExcess() public {
        ERC20Handler handler = new ERC20Handler();
        Bridge bridge = new Bridge(handler);
        vm.deal(address(this), 5 ether);
        uint256 beforeBal = address(this).balance;

        bridge.deposit{value: 5 ether}(111, keccak256("ERC20"), "");

        assertEq(address(handler).balance, 0, "handler does not keep the overpay");
        assertEq(address(bridge).balance, 1 ether, "only the 1 ether fee stays");
        assertEq(address(this).balance, beforeBal - 1 ether, "4 ether was refunded");
        console2.log("overpay caller paid", beforeBal - address(this).balance);
        console2.log("overpay handler balance", address(handler).balance);
    }

    /// Exact fee still works: 1 ether stays on the bridge, no refund is due, handler holds 0.
    function test_patched_exactFeeStillDeposits() public {
        ERC20Handler handler = new ERC20Handler();
        Bridge bridge = new Bridge(handler);
        vm.deal(address(this), 1 ether);

        bridge.deposit{value: 1 ether}(111, keccak256("ERC20"), "");

        assertEq(address(this).balance, 0, "exact fee spent");
        assertEq(address(bridge).balance, 1 ether, "bridge holds the fee");
        assertEq(address(handler).balance, 0, "handler holds nothing");
    }
}

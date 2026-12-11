// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): on a successful _sendASD the
// router refunds the msg.value it did not use to _cantoRefundAddress, the fix Canto shipped
// in Plex-Engineer/ASD-V2 commit 8f6ca86 (PR #6). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac.sol";

/// Accepts native value, standing in for the LayerZero OFT that is paid `_feeForSend`.
contract FeeSink {
    receive() external payable {}
}

// Patch verification for finding 32129 (native gas stuck in ASDRouter on a successful send).
// The control (1 ETH stuck on the original router) is the PoC's own test,
// test/32129-h-01-native-gas-tokens-can-become-stuck-in-asdrouter-contrac_exp.sol.
//
// Run offline: forge test --offline -vv
contract ASDRouterStuckNativePatchTest is Test {
    /// Same run, patched router: the 1 ETH is refunded, so the Exploit's
    /// "native not stuck on router" check fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(e), e.GAS());

        vm.expectRevert(bytes("native not stuck on router"));
        e.run();

        assertEq(address(e.router()).balance, 0, "router holds no native");
        assertEq(address(e).balance, e.GAS(), "caller keeps its 1 ETH");
        assertEq(e.asd().balanceOf(address(e.router())), e.AMOUNT(), "run rolled back");
    }

    /// The same same-chain send, made directly: ASD is delivered and the whole 1 ETH
    /// goes to the refund address, so the router's native balance stays zero.
    function test_patched_sameChainSendRefundsMsgValue() public {
        MockASD asd = new MockASD();
        ASDRouter router = new ASDRouter(1);
        address recv = makeAddr("recv");
        address ref = makeAddr("ref");
        asd.mint(address(router), 1000e18);

        OftComposeMessage memory payload = OftComposeMessage({
            _dstLzEid: 1,
            _dstReceiver: recv,
            _cantoAsdAddress: address(asd),
            _cantoRefundAddress: ref,
            _feeForSend: 0
        });

        router.sendOnCanto{value: 1 ether}(bytes32(0), payload, 1000e18);
        emit log_named_decimal_uint("refund address received", ref.balance, 18);
        assertEq(asd.balanceOf(recv), 1000e18, "ASD delivered");
        assertEq(ref.balance, 1 ether, "msg.value refunded");
        assertEq(address(router).balance, 0, "router native balance zero");

        // A send without msg.value still works and refunds nothing.
        asd.mint(address(router), 5e18);
        router.sendOnCanto(bytes32(uint256(1)), payload, 5e18);
        assertEq(asd.balanceOf(recv), 1005e18, "second delivery");
        assertEq(ref.balance, 1 ether, "no extra refund");
        assertEq(address(router).balance, 0, "router still zero");
    }

    /// Cross-chain success: only _feeForSend is spent, the excess is refunded.
    function test_patched_crossChainSendRefundsExcessFee() public {
        ASDRouter router = new ASDRouter(1);
        FeeSink oft = new FeeSink();
        address ref = makeAddr("ref");

        OftComposeMessage memory payload = OftComposeMessage({
            _dstLzEid: 2,
            _dstReceiver: makeAddr("remote"),
            _cantoAsdAddress: address(oft),
            _cantoRefundAddress: ref,
            _feeForSend: 0.3 ether
        });

        router.sendOnCanto{value: 1 ether}(bytes32(0), payload, 1000e18);
        emit log_named_decimal_uint("fee paid to OFT", address(oft).balance, 18);
        emit log_named_decimal_uint("excess refunded", ref.balance, 18);
        assertEq(address(oft).balance, 0.3 ether, "fee paid");
        assertEq(ref.balance, 0.7 ether, "excess refunded");
        assertEq(address(router).balance, 0, "router native balance zero");

        // An exact fee leaves nothing to refund.
        router.sendOnCanto{value: 0.3 ether}(bytes32(uint256(1)), payload, 1000e18);
        assertEq(address(oft).balance, 0.6 ether, "second fee paid");
        assertEq(ref.balance, 0.7 ether, "no extra refund");
        assertEq(address(router).balance, 0, "router still zero");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy (patch/fix.diff): stargateSwap refunds surplus native gas to
// msg.sender, the change Mugen shipped in Products commit c8cf19dd9c. The
// Exploit and the attack it runs are otherwise the original file.
import "../patch/src/test/20422-h-01-anyone-can-use-or-steal-arbitrumswaps-native-asset-bala.sol";

// Patch verification for finding 20422 (ArbitrumSwaps parks Stargate refunds).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/20422-h-01-anyone-can-use-or-steal-arbitrumswaps-native-asset-bala_exp.sol.
//
// Run offline from the registry folder:
// forge test --offline -vv
contract ArbitrumSwapsPatchTest is Test {
    receive() external payable {}

    /// Same attack, patched router: the surplus is sent to the Exploit, which
    /// cannot receive it, so the router reverts and the thief is never called.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("refund"));
        e.run{value: 3 ether}();

        assertEq(address(e.thief()).balance, 0, "thief got nothing");
        assertEq(address(e.swaps()).balance, 0, "no parked refund");
        assertEq(address(e.router()).balance, 0, "bridged 1 ETH rolled back");
        emit log_named_uint("thief", address(e.thief()).balance);
        emit log_named_uint("swaps", address(e.swaps()).balance);
        emit log_named_uint("router", address(e.router()).balance);
    }

    /// An honest caller gets the 2 ETH surplus back, the router keeps the 1 ETH
    /// that was bridged, and a later thief finds nothing. The caller can still
    /// wrap and unwrap their own 1 ETH through the same two steps.
    function test_patched_callerKeepsRefundAndWithdrawsOwnEth() public {
        WETH weth = new WETH();
        MockStargateRouter router = new MockStargateRouter();
        ArbitrumSwaps swaps = new ArbitrumSwaps(weth, router);

        uint256 before = address(this).balance;
        swaps.stargateSwap{value: 3 ether}();
        assertEq(address(swaps).balance, 0, "no parked refund");
        assertEq(address(this).balance, before - 1 ether, "caller kept the 2 ETH refund");
        assertEq(address(router).balance, 1 ether, "1 ETH stayed bridged");

        Thief thief = new Thief(swaps);
        thief.steal();
        assertEq(address(thief).balance, 0, "nothing to steal");
        assertEq(address(swaps).balance, 0, "still empty after steal");
        assertEq(address(router).balance, 1 ether, "bridge amount unchanged");

        uint8[] memory steps = new uint8[](2);
        steps[0] = swaps.WETH_DEPOSIT();
        steps[1] = swaps.WETH_WITHDRAW();
        bytes[] memory data = new bytes[](2);
        data[1] = abi.encode(address(this));
        uint256 mid = address(this).balance;
        swaps.arbitrumSwaps{value: 1 ether}(steps, data);
        assertEq(address(this).balance, mid, "own 1 ETH returned");
        assertEq(address(swaps).balance, 0, "router empty after own withdraw");
        assertEq(weth.balanceOf(address(swaps)), 0, "no WETH left on the router");
        emit log_named_uint("caller net paid", before - address(this).balance);
        emit log_named_uint("router", address(router).balance);
        emit log_named_uint("thief", address(thief).balance);
    }
}

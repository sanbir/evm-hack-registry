// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OrderHandler._callback catches a
// callback revert without decoding its data, the fix GMX shipped in gmx-synthetics b0bac262.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/18634-h-8-malicious-revert-reasons-with-faked-lengths-can-disrupt.sol";

/// An honest receiver: the callback succeeds inside the 10240 gas stipend.
contract HonestCallback is IOrderCallbackReceiver {
    event Executed(bytes32 key, uint256 collateral);

    function afterOrderExecution(bytes32 key, uint256 collateral) external {
        emit Executed(key, collateral);
    }
}

/// A receiver that reverts with a normal, correctly sized Error(string).
contract ReasonCallback is IOrderCallbackReceiver {
    function afterOrderExecution(bytes32, uint256) external pure {
        revert("Unauthorized");
    }
}

// Patch verification for finding 18634 (GMX getRevertMessage trusts a faked string length).
// The control (the liquidation runs out of gas on the original code) is the PoC's own test,
// test/18634-h-8-malicious-revert-reasons-with-faked-lengths-can-disrupt_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18634PatchTest is Test {
    address internal constant ACCOUNT = 0x1111111111111111111111111111111111111111;
    address internal constant INSURANCE = 0x3333333333333333333333333333333333333333;

    event AfterOrderExecutionError(bytes32 key, string reason, bool hasReason);

    // The keeper's call, with the handler's own 400000 gas budget (KEEPER_GAS).
    function _liquidate(OrderHandler h, bytes32 key) internal returns (bool ok) {
        (ok,) = address(h).call{gas: 400_000}(abi.encodeWithSelector(OrderHandler.executeLiquidation.selector, key));
    }

    /// Same attack, patched handler: the 400000-gas liquidation completes and seizes the
    /// 1000 USDC, so the exploit's check that it ran out of gas fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OrderHandler h = e.handler();
        CollateralToken token = e.token();
        FakedLengthCallback cb = e.callback();
        assertEq(h.keeperGas(), 400_000, "keeper budget");

        vm.expectRevert(bytes("liquidation did not run out of gas"));
        e.run();

        // The run was rolled back: no position, nothing locked, nothing paid.
        assertEq(h.locked(ACCOUNT), 0, "rolled back");
        assertEq(token.balanceOf(INSURANCE), 0, "rolled back");

        // The callback still forges the length word: 100 bytes claiming 100000000000.
        try cb.afterOrderExecution{gas: 10_240}(bytes32(0), 0) {
            revert("callback did not revert");
        } catch (bytes memory reason) {
            uint256 stated;
            assembly {
                stated := mload(add(reason, 68))
            }
            assertEq(reason.length, 100, "short revert payload");
            assertEq(stated, 100_000_000_000, "faked length word");
        }

        // The same position and the same keeper budget, step by step: the liquidation completes.
        bytes32 key = h.openPosition(ACCOUNT);
        assertEq(token.balanceOf(address(h)), 1000 ether, "1000 escrowed");
        vm.expectEmit(address(h));
        emit AfterOrderExecutionError(key, "", false);
        assertTrue(_liquidate(h, key), "liquidation completes within 400000 gas");

        assertTrue(h.seized(), "seized");
        assertTrue(h.filled(key), "order filled");
        assertEq(h.locked(ACCOUNT), 0, "escrow released");
        assertEq(token.balanceOf(address(h)), 0, "handler emptied");
        assertEq(token.balanceOf(INSURANCE), 1000 ether, "insurance received 1000");
        console2.log("insurance", token.balanceOf(INSURANCE));
        console2.log("handler", token.balanceOf(address(h)));
    }

    /// The handler still serves honest positions: with a callback that succeeds the
    /// liquidation runs the callback once and seizes the collateral.
    function test_patched_honestCallbackLiquidates() public {
        CollateralToken token = new CollateralToken();
        HonestCallback cb = new HonestCallback();
        OrderHandler h = new OrderHandler(token, address(cb));
        bytes32 key = h.openPosition(ACCOUNT);

        vm.expectEmit(address(cb));
        emit HonestCallback.Executed(key, 1000 ether);
        assertTrue(_liquidate(h, key), "liquidation ok");
        assertTrue(h.seized(), "seized");
        assertEq(token.balanceOf(INSURANCE), 1000 ether, "insurance received 1000");
        assertEq(token.balanceOf(address(h)), 0, "handler emptied");
    }

    /// A callback that reverts with an ordinary reason is still caught: the error event is
    /// emitted (without the decoded reason) and the liquidation goes on to seize.
    function test_patched_revertingCallbackStillLiquidates() public {
        CollateralToken token = new CollateralToken();
        ReasonCallback cb = new ReasonCallback();
        OrderHandler h = new OrderHandler(token, address(cb));
        bytes32 key = h.openPosition(ACCOUNT);

        vm.expectEmit(address(h));
        emit AfterOrderExecutionError(key, "", false);
        assertTrue(_liquidate(h, key), "liquidation ok");
        assertTrue(h.seized(), "seized");
        assertEq(h.locked(ACCOUNT), 0, "escrow released");
        assertEq(token.balanceOf(INSURANCE), 1000 ether, "insurance received 1000");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): OrderHandler.afterOrderCancellation
// catches the callback's revert without binding reasonBytes, so the revert data is never
// copied, decoded or logged, as GMX shipped in gmx-synthetics b0bac262. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/18632-h-6-keepers-can-be-forced-to-waste-gas-with-long-revert-mess.sol";

/// A well-behaved order callback.
contract GoodCallback is IOrderCallbackReceiver {
    uint256 public calls;
    bytes32 public lastKey;

    function afterOrderCancellation(bytes32 key, OrderLib.Props memory) external override {
        calls += 1;
        lastKey = key;
    }
}

/// A callback that reverts with a short reason.
contract ShortRevertCallback is IOrderCallbackReceiver {
    function afterOrderCancellation(bytes32, OrderLib.Props memory) external pure override {
        revert("nope");
    }
}

// Patch verification for finding 18632 (GMX H-6, keepers griefed by long callback reverts).
// The control (the batch reverts on the original code) is the PoC's own test,
// test/18632-h-6-keepers-can-be-forced-to-waste-gas-with-long-revert-mess_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18632PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant HONEST = 0x2222222222222222222222222222222222222222;

    event AfterOrderCancellationError(bytes32 key, OrderLib.Props order, string reason, bytes reasonBytes);

    /// Same run, patched handler: the keeper batch no longer runs out of gas, so the
    /// exploit's own check that it did fails and the run is rolled back. Replaying the same
    /// two orders with the same 720,000 budget fills the honest order and pays it out.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        OrderHandler handler = e.handler();
        CollateralToken token = e.token();

        vm.expectRevert(bytes("keeper batch did not revert"));
        e.run();

        // The run was rolled back: no orders, nothing escrowed.
        assertEq(handler.ordersCount(), 0, "rolled back");
        assertEq(token.balanceOf(address(handler)), 0, "nothing escrowed");

        // Same steps as Exploit.run(), outside the exploit's assertions.
        bytes32 attackKey =
            handler.createOrder(ATTACKER, address(e.callback()), 0, handler.CALLBACK_GAS_LIMIT());
        bytes32 honestKey = handler.createOrder(HONEST, address(0), handler.HONEST_COLLATERAL(), 0);
        assertEq(handler.lockedOf(HONEST), 1000 ether, "escrowed before the batch");
        uint256 budget = handler.keeperBudget();
        assertEq(budget, 720_000, "same once-counted budget");

        uint256 g0 = gasleft();
        (bool ok,) = address(handler).call{gas: budget}(
            abi.encodeWithSelector(handler.executeBatch.selector, attackKey, honestKey)
        );
        uint256 used = g0 - gasleft();

        assertTrue(ok, "keeper batch completes");
        assertTrue(handler.isFilled(attackKey), "malicious order processed");
        assertTrue(handler.isFilled(honestKey), "honest order filled");
        assertEq(handler.lockedOf(HONEST), 0, "escrow released");
        assertEq(token.balanceOf(address(handler)), 0, "handler holds nothing");
        assertEq(token.balanceOf(HONEST), 1000 ether, "honest trader paid 1000 USDC");
        assertEq(handler.filledCount(), 2, "both orders executed");
        console2.log("patched batch ok", ok);
        console2.log("patched batch gas used", used);
        console2.log("honest paid", token.balanceOf(HONEST));
    }

    /// The patched handler still runs callbacks and still reports failed ones: a callback that
    /// succeeds is called once with its key, a callback that reverts is caught and logged
    /// (without its reason), and every order in the batch is filled and paid out.
    function test_patched_callbacksStillRunAndFailuresAreLogged() public {
        CollateralToken token = new CollateralToken();
        OrderHandler handler = new OrderHandler(token);
        GoodCallback good = new GoodCallback();
        ShortRevertCallback bad = new ShortRevertCallback();

        bytes32 goodKey = handler.createOrder(address(0xA11CE), address(good), 300 ether, 100_000);
        bytes32 badKey = handler.createOrder(address(0xB0B), address(bad), 200 ether, 100_000);

        OrderLib.Props memory badOrder = OrderLib.Props({
            account: address(0xB0B), callbackAddr: address(bad), gasLimit: 100_000, collateral: 200 ether, filled: false
        });
        vm.expectEmit(address(handler));
        emit AfterOrderCancellationError(badKey, badOrder, "", "");
        handler.executeBatch(goodKey, badKey);

        assertEq(good.calls(), 1, "good callback ran once");
        assertEq(good.lastKey(), goodKey, "with its key");
        assertTrue(handler.isFilled(goodKey), "good order filled");
        assertTrue(handler.isFilled(badKey), "order with reverting callback still filled");
        assertEq(token.balanceOf(address(0xA11CE)), 300 ether, "alice paid");
        assertEq(token.balanceOf(address(0xB0B)), 200 ether, "bob paid");
        assertEq(handler.lockedOf(address(0xA11CE)), 0, "alice escrow released");
        assertEq(handler.lockedOf(address(0xB0B)), 0, "bob escrow released");
        assertEq(token.balanceOf(address(handler)), 0, "handler empty");
    }
}

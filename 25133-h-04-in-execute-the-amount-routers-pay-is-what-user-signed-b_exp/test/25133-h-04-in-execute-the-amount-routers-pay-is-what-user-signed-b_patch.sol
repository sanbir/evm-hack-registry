// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched BridgeFacet: the fast path takes its liquidity fee on bridgedAmount
// (the amount reconcile credits), not on ExecuteArgs.amount. The Exploit is
// the original one, including the checks that expect the signed-amount debit.
import "../patch/src/test/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b.sol";

// Patch verification for finding 25133 (Connext H-04).
// The control (the signed-amount debit happens on the original code) is the PoC's
// own test, test/25133-h-04-in-execute-the-amount-routers-pay-is-what-user-signed-b_exp.sol.
//
// Run offline: forge test --offline -vv
contract ConnextRouterSlippagePatchTest is Test {
    /// Same run, patched facet: the debit is the fee on bridged 90, so the exploit's
    /// check for a 99.95 debit reverts and the router's 200 LOCAL seed is unchanged.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 seed = e.ROUTER_SEED();

        vm.expectRevert(bytes("debited signed-based amount"));
        e.run();

        assertEq(e.bridge().routerBalances(e.router(), address(e.local())), seed, "router inventory unchanged");
        assertEq(e.bridge().bridgedAmount(keccak256("xfer-1")), 0, "xcall rolled back");
        assertFalse(e.bridge().reconciledTransfers(keccak256("xfer-1")), "reconcile did not stick");
        console2.log("router seed still");
        console2.log(seed);
    }

    /// A fast transfer with origin slippage, and one without. In both cases the
    /// router is debited the fee-adjusted bridged amount and credited the full
    /// bridged amount, so it earns the fee. ExecuteArgs.amount is not the debit.
    function test_patched_fastPathPaysBridgedAmount() public {
        Exploit e = new Exploit();
        BridgeFacet bridge = e.bridge();
        address router = e.router();
        address local = address(e.local());
        uint256 seed = e.ROUTER_SEED();

        bytes32 id = keccak256("honest-slip");
        bridge.xcall(id, local, 100 ether, 90 ether);
        address[] memory routers = new address[](1);
        routers[0] = router;
        // Same args shape as the exploit: amount is the signed 100, not the bridged 90.
        bridge.execute(
            id, ExecuteArgs({amount: 100 ether, local: local, routers: routers, recipient: address(this)})
        );

        uint256 debit = (90 ether * bridge.LIQ_FEE_NUM()) / bridge.LIQ_FEE_DEN();
        uint256 afterExec = bridge.routerBalances(router, local);
        assertEq(seed - afterExec, debit, "debited fee on bridged 90");
        uint256 signedDebit = (100 ether * bridge.LIQ_FEE_NUM()) / bridge.LIQ_FEE_DEN();
        assertLt(debit, signedDebit, "less than the signed-amount debit");

        bridge.reconcile(id, local);
        uint256 afterSlip = bridge.routerBalances(router, local);
        assertEq(afterSlip - afterExec, 90 ether, "credited bridged 90");
        assertEq(afterSlip, seed + (90 ether - debit), "router earned the fee");
        assertGt(afterSlip, seed, "slippage gap is not a router loss");

        // No slippage: signed == bridged. The fee is taken on that amount, then
        // the full amount is credited back.
        bytes32 id2 = keccak256("honest-flat");
        uint256 amt = 50 ether;
        bridge.xcall(id2, local, amt, amt);
        bridge.execute(id2, ExecuteArgs({amount: amt, local: local, routers: routers, recipient: address(this)}));
        uint256 debit2 = (amt * bridge.LIQ_FEE_NUM()) / bridge.LIQ_FEE_DEN();
        uint256 mid = bridge.routerBalances(router, local);
        assertEq(afterSlip - mid, debit2, "flat path debits the fee-adjusted amount");
        bridge.reconcile(id2, local);
        uint256 endBal = bridge.routerBalances(router, local);
        assertEq(endBal, mid + amt, "flat path credits the bridged amount");
        assertEq(endBal, afterSlip + (amt - debit2), "flat path also earns the fee");

        console2.log("debit on 90");
        console2.log(debit);
        console2.log("router after slippage cycle");
        console2.log(afterSlip);
        console2.log("router after flat cycle");
        console2.log(endBal);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Router.updateOrder
// calls _autoTopUp(receivedWnt) instead of _autoTopUp(0), so the wrapped native
// the subaccount just deposited is included in the refund. Everything else is
// byte-for-byte the vulnerable file, including FixedRouter and the Exploit.
import "../patch/src/test/51986-execution-fee-might-not-be-refunded-to-subaccounts-when-upda.sol";

// Patch verification for finding 51986 (execution fee not refunded on subaccount
// order update). The control (the 0.3 WNT deposit is not refunded on the original
// code) is the PoC's own test,
// test/51986-execution-fee-might-not-be-refunded-to-subaccounts-when-upda_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding51986PatchTest is Test {
    uint256 internal constant FEE = 0.3 ether;
    uint256 internal constant START = 1 ether;
    uint256 internal constant GAS_SPENT = 0.001 ether;
    uint256 internal constant CAP = 0.5 ether;
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same Exploit, patched Router: the update refunds gas plus the 0.3 WNT
    /// deposit, so the run's "gas only" check reverts and nothing is marked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Wnt wnt = e.wnt();
        Router buggy = e.buggy();
        address sub = address(e.buggySub());

        assertEq(wnt.balanceOf(sub), START, "setup: subaccount holds 1 WNT");
        assertEq(wnt.balanceOf(address(buggy)), 1 ether, "setup: router holds refund inventory");

        vm.expectRevert(bytes("gas only"));
        e.run();

        // The run was rolled back: the subaccount still holds its start balance,
        // the order fee was not stored, and the sink was not marked.
        assertEq(wnt.balanceOf(sub), START, "subaccount still holds 1 WNT");
        assertEq(buggy.executionFee(), 0, "order fee rolled back");
        assertEq(buggy.refunded(), 0, "refund rolled back");
        assertEq(e.harm().balanceOf(SINK), 0, "nothing marked unrefunded");
        assertEq(e.missing(), 0, "gap not recorded");

        console2.log("subaccount after blocked run", wnt.balanceOf(sub));
        console2.log("sink UNREFUNDED", e.harm().balanceOf(SINK));
    }

    /// An honest update still records the deposit and refunds gas plus that
    /// deposit. A zero-deposit update refunds only the gas term. The 0.5 WNT
    /// cap still binds when gas plus the deposit would exceed it.
    function test_patched_updateRefundsDepositAndGas() public {
        Wnt wnt = new Wnt();
        Subaccount sub = new Subaccount();
        Router router = new Router(address(wnt), address(sub));

        wnt.mint(address(sub), START);
        wnt.mint(address(router), 1 ether);
        sub.approve(address(wnt), address(router), type(uint256).max);

        router.updateOrder(FEE);
        assertEq(router.executionFee(), FEE, "order records the 0.3 deposit");
        assertEq(router.refunded(), GAS_SPENT + FEE, "refund is gas + deposit");
        // START - 0.3 + 0.301 = 1.001; the extra 0.001 is the gas-term refund
        // paid from the router's inventory, matching the control router.
        assertEq(wnt.balanceOf(address(sub)), 1.001 ether, "refunded 0.301 after depositing 0.3");

        router.updateOrder(0);
        assertEq(router.executionFee(), FEE, "zero deposit leaves the stored fee");
        assertEq(router.refunded(), GAS_SPENT, "zero deposit refunds only gas");
        assertEq(wnt.balanceOf(address(sub)), 1.002 ether, "gas term refunded again");

        wnt.mint(address(sub), 1 ether);
        router.updateOrder(0.6 ether);
        assertEq(router.executionFee(), FEE + 0.6 ether, "large deposit recorded");
        assertEq(router.refunded(), CAP, "cap still binds");
        assertEq(wnt.balanceOf(address(router)), 1 ether + FEE + 0.6 ether - (GAS_SPENT + FEE) - GAS_SPENT - CAP, "router inventory");

        console2.log("honest refund after 0.3 deposit", GAS_SPENT + FEE);
        console2.log("capped refund", router.refunded());
    }
}

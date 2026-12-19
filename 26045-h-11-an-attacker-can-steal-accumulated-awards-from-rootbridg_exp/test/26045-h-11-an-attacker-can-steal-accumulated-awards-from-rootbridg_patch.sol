// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _retrySettlement sets
// userFeeInfo.gasToBridgeOut = 0 after recording it, the clear recommended in
// code-423n4/2023-05-maia-findings#645. Everything else is the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/26045-h-11-an-attacker-can-steal-accumulated-awards-from-rootbridg.sol";

// Patch verification for finding 26045 (RootBridgeAgent retrySettlement reuses
// userFeeInfo.gasToBridgeOut). The control (the batch drains the reserve on the
// original code) is the PoC's own test,
// test/26045-h-11-an-attacker-can-steal-accumulated-awards-from-rootbridg_exp.sol.
//
// Run offline:
// forge test --offline -vv
contract MaiaRetrySettlementPatchTest is Test {
    /// Same Exploit.run(), patched agent: the one payment is spent once, so the
    /// exploit's own profit check reverts and the reserve is unchanged.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        WrappedNative weth = exp.weth();
        RootBridgeAgent agent = exp.agent();

        assertEq(weth.balanceOf(address(exp)), 1 ether, "setup: 1 WETH stake");
        assertEq(weth.balanceOf(address(agent)), 100 ether, "setup: 100 WETH reserve");

        vm.expectRevert(bytes("attacker must profit"));
        exp.run();

        // The run rolled back. The stake and the accumulated-awards reserve are intact,
        // and the DAO can still sweep the booked 100 WETH.
        assertEq(weth.balanceOf(address(exp)), 1 ether, "stake intact");
        assertEq(weth.balanceOf(address(agent)), 100 ether, "reserve intact");
        assertEq(agent.accumulatedFees(), 100 ether + 1, "book unchanged");

        vm.prank(address(exp));
        agent.sweep();
        assertEq(weth.balanceOf(address(agent)), 0, "reserve swept");
        assertEq(weth.balanceOf(address(exp)), 101 ether, "dao received the 100 WETH awards plus the stake");

        emit log_named_uint("patched attacker WETH after rollback", 1 ether);
        emit log_named_uint("patched reserve before sweep", 100 ether);
        emit log_named_uint("patched sweep paid", 100 ether);
    }

    /// One retry still spends exactly the payment that funded it, and a batch of three
    /// retries spends that payment once. sweep() of the awards still succeeds.
    function test_patched_onePaymentFundsOneBridgeOut() public {
        _assertFairRetry(1, 1 ether);
        _assertFairRetry(3, 1 ether);
    }

    function _assertFairRetry(uint256 n, uint128 gasToBridgeOut) internal {
        WrappedNative weth = new WrappedNative();
        RootBridgeAgent agent = new RootBridgeAgent(1, weth, address(this));
        agent.setBranchRefundSink(address(this));

        weth.mint(address(this), 100 ether);
        weth.approve(address(agent), type(uint256).max);
        agent.seedReserve(100 ether);
        weth.mint(address(this), gasToBridgeOut);

        for (uint32 i = 0; i < uint32(n); ++i) {
            agent.seedFailedSettlement(i + 1, address(this), 2, gasToBridgeOut);
        }

        uint256 start = weth.balanceOf(address(this));
        uint32[] memory nonces = new uint32[](n);
        for (uint256 i = 0; i < n; ++i) {
            nonces[i] = uint32(i + 1);
        }
        agent.anyExecuteRetryBatch(nonces, gasToBridgeOut, gasToBridgeOut);

        assertEq(weth.balanceOf(address(this)), start, "payer is not ahead");
        assertEq(weth.balanceOf(address(agent)), 100 ether, "reserve untouched");
        assertEq(agent.accumulatedFees(), 100 ether + 1, "book unchanged");

        (,, uint128 gas0,, SettlementStatus status0) = agent.getSettlement(1);
        assertEq(gas0, gasToBridgeOut, "first settlement records the payment");
        assertEq(uint256(status0), uint256(SettlementStatus.Success), "first settlement retried");
        if (n > 1) {
            (,, uint128 gas1,, SettlementStatus status1) = agent.getSettlement(2);
            (,, uint128 gas2,, SettlementStatus status2) = agent.getSettlement(3);
            assertEq(gas1, 0, "second settlement records 0");
            assertEq(gas2, 0, "third settlement records 0");
            assertEq(uint256(status1), uint256(SettlementStatus.Success), "second settlement retried");
            assertEq(uint256(status2), uint256(SettlementStatus.Success), "third settlement retried");
        }

        uint256 daoBefore = weth.balanceOf(address(this));
        agent.sweep();
        assertEq(weth.balanceOf(address(agent)), 0, "sweep emptied the reserve");
        assertEq(weth.balanceOf(address(this)) - daoBefore, 100 ether, "sweep paid the booked awards");

        emit log_named_uint("retries", n);
        emit log_named_uint("payer WETH unchanged", start);
        emit log_named_uint("sweep paid", 100 ether);
    }
}

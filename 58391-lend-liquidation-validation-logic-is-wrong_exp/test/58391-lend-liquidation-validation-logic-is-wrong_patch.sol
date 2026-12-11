// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter._checkLiquidationValid
// passes borrowAmount = 0 to getHypotheticalAccountLiquidityCollateral instead of payload.amount
// (the collateral seize amount), as the audit's mitigation asks. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58391-lend-liquidation-validation-logic-is-wrong.sol";

// Patch verification for finding 58391 (Lend V2 H-22, cross-chain liquidation check misuses
// payload.amount). The control (the attack succeeds on the original code) is the PoC's own test,
// test/58391-lend-liquidation-validation-logic-is-wrong_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58391PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant BORROWER = address(0xB0B);
    address internal constant LIQUIDATOR = address(0x1A11);

    function _payload(address borrower, address lToken, address liquidator, uint256 seize)
        internal
        pure
        returns (CrossChainRouter.LZPayload memory)
    {
        return CrossChainRouter.LZPayload({
            amount: seize,
            borrowIndex: 0,
            collateral: 0,
            sender: borrower,
            destlToken: lToken,
            liquidator: liquidator,
            srcToken: address(0),
            contractType: 3 // CrossChainLiquidationExecute
        });
    }

    /// Same run, patched router: the healthy borrower (1000e18 collateral vs 500e18 borrow) is
    /// not liquidatable, `liquidate` returns false, and the exploit's own check that the
    /// liquidation happened reverts. Nothing is seized.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LendStorage lend = e.lend();
        CrossChainRouter router = e.router();
        LToken lToken = e.collateralLToken();
        MiniToken sink = e.sink();

        vm.expectRevert(bytes("bug not triggered: healthy position was not flagged liquidatable"));
        e.run();

        assertEq(sink.balanceOf(SINK), 0, "no seized collateral at the sink");
        assertEq(lend.totalInvestment(address(e), address(lToken)), 0, "attacker seized nothing");

        // The same healthy position and the same 600e18 seize message, sent straight to the router.
        lend.setAccountBorrow(BORROWER, 500e18);
        lend.updateTotalInvestment(BORROWER, address(lToken), 1000e18);
        bool executed = router.liquidate(_payload(BORROWER, address(lToken), address(e), 600e18));

        assertFalse(executed, "healthy position rejected");
        assertEq(lend.totalInvestment(BORROWER, address(lToken)), 1000e18, "borrower keeps all 1000e18 collateral");
        assertEq(lend.totalInvestment(address(e), address(lToken)), 0, "attacker seized nothing");
        emit log_named_uint("borrower collateral after", lend.totalInvestment(BORROWER, address(lToken)));
    }

    /// Liquidation still works for a position that really is underwater (borrow > collateral),
    /// and a position at exactly borrow == collateral is still rejected, as with `borrowed > collateral`.
    function test_patched_underwaterPositionStillLiquidated() public {
        LToken lToken = new LToken();
        LendStorage lend = new LendStorage();
        CrossChainRouter router = new CrossChainRouter(lend);

        // Boundary: borrow == collateral is not liquidatable.
        lend.setAccountBorrow(BORROWER, 1000e18);
        lend.updateTotalInvestment(BORROWER, address(lToken), 1000e18);
        assertFalse(router.liquidate(_payload(BORROWER, address(lToken), LIQUIDATOR, 600e18)), "at the boundary");
        assertEq(lend.totalInvestment(BORROWER, address(lToken)), 1000e18, "nothing seized at the boundary");

        // Underwater: 1100e18 borrowed against 1000e18 collateral -> liquidation executes.
        lend.setAccountBorrow(BORROWER, 1100e18);
        assertTrue(router.liquidate(_payload(BORROWER, address(lToken), LIQUIDATOR, 600e18)), "underwater liquidated");
        assertEq(lend.totalInvestment(BORROWER, address(lToken)), 400e18, "600e18 seized from the borrower");
        assertEq(lend.totalInvestment(LIQUIDATOR, address(lToken)), 600e18, "credited to the liquidator");
        emit log_named_uint("liquidator seized", lend.totalInvestment(LIQUIDATOR, address(lToken)));
    }
}

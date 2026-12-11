// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): liquidateCrossChain pulls the
// repayment from the liquidator into the router before it dispatches the Chain-A seize,
// and the LiquidationSuccess handler repays from that escrow instead of pulling again.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/58379-lend-malicious-liquidator-can-liquidate-without-providing-collateral.sol";

// Patch verification for finding 58379 (cross-chain liquidation without repayment).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58379-lend-malicious-liquidator-can-liquidate-without-providing-collateral_exp.sol.
//
// Run offline: forge test --offline -vv
contract Lend58379PatchTest is Test {
    address internal constant BORROWER = address(0xB0770);

    /// Same attack, patched router: the liquidator holds no borrow token and gave no
    /// approval, so the escrow pull underflows and the seize is never dispatched.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken collateral = e.collateral();
        SourceChainRouter source = e.source();
        CrossChainRouter router = e.router();

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // No collateral left Chain A, no seize message was sent, the debt is untouched.
        assertEq(collateral.balanceOf(address(e)), 0, "liquidator got collateral");
        assertEq(collateral.balanceOf(address(source)), 50e18, "collateral left Chain A");
        assertEq(source.outboxLength(), 0, "seize was dispatched");
        assertEq(router.borrowerDebt(BORROWER), 100e18, "debt changed");
        assertEq(e.profit(), 0, "attacker profit");
    }

    /// An honest liquidator still works: it pays the 50e18 repayment exactly once (into
    /// escrow), receives the 48.6e18 liquidator share on Chain A, and the LiquidationSuccess
    /// message deducts the borrower's debt from 100e18 to 50e18.
    function test_patched_honestLiquidationRepaysOnceAndDeductsDebt() public {
        Exploit e = new Exploit(); // deploys and wires the two routers; run() is not called
        MiniToken collateral = e.collateral();
        MiniToken borrowToken = e.borrowToken();
        SourceChainRouter source = e.source();
        CrossChainRouter router = e.router();

        borrowToken.mint(address(this), 50e18);
        borrowToken.approve(address(router), 50e18);

        router.liquidateCrossChain(BORROWER, 50e18, 1, address(collateral), address(borrowToken));

        // Repayment escrowed on Chain B; seize executed on Chain A.
        assertEq(borrowToken.balanceOf(address(this)), 0, "liquidator still holds repayment");
        assertEq(borrowToken.balanceOf(address(router)), 50e18, "repayment not escrowed");
        assertEq(collateral.balanceOf(address(this)), 48.6e18, "liquidator share");
        assertEq(source.outboxLength(), 1, "no LiquidationSuccess queued");

        // LiquidationSuccess now succeeds without any further approval and deducts the debt.
        router.deliverLiquidationSuccess(source.outbox(0));
        assertEq(router.borrowerDebt(BORROWER), 50e18, "debt not deducted");
        assertEq(borrowToken.balanceOf(address(router)), 50e18, "repayment taken twice or lost");
        assertEq(borrowToken.allowance(address(this), address(router)), 0, "allowance used once");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter._handleLiquidationSuccess
// resolves Chain B's lToken from payload.srcToken (LendStorage.underlyingTolToken) and matches the
// borrow on that lToken and payload.srcToken, instead of looking up the Chain A payload.destlToken.
// LendStorage gains the reverse underlying -> lToken map that LEND's real LendStorage keeps.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58373-h-4-cross-chain-liquidation-uses-incorrect-ltoken-address-pr.sol";

// Patch verification for finding 58373 (LEND H-4, cross-chain liquidation uses the Chain A lToken).
// The control (the seize happens and the debt stays open on the original code) is the PoC's own
// test, test/58373-h-4-cross-chain-liquidation-uses-incorrect-ltoken-address-pr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58373PatchTest is Test {
    address internal constant BORROWER = address(0xB0B);
    address internal constant CHAIN_B_LTOKEN = address(0xBEEF);
    address internal constant BORROWED = address(0xA55E7);

    /// Same run, patched router: the success handler finds the Chain B borrow and clears the
    /// 800 debt, so the exploit's check that the debt stayed open reverts with "debt repaid"
    /// and the seize-without-repayment state never exists.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CrossChainRouter router = e.router();
        ERC20Mini collateral = e.collateral();
        assertEq(router.debt(BORROWER), 800 ether, "setup: debt open");
        assertEq(collateral.balanceOf(address(router)), 1000 ether, "setup: collateral held");

        vm.expectRevert(bytes("debt repaid"));
        e.run();

        // The whole run was rolled back: no collateral left the router without its debt being cleared.
        assertEq(collateral.balanceOf(address(e)), 0, "liquidator kept nothing");
        assertEq(collateral.balanceOf(address(router)), 1000 ether, "collateral still in router");
        assertEq(router.debt(BORROWER), 800 ether, "position untouched by the reverted run");
        assertFalse(router.repaymentApplied(), "rolled back");

        // The same liquidation, executed directly, now repays the borrow together with the seize.
        router.liquidate(BORROWER);
        assertEq(collateral.balanceOf(address(this)), 1000 ether, "seized");
        assertEq(router.debt(BORROWER), 0, "debt cleared with the seize");
        assertTrue(router.repaymentApplied(), "repayment ran");
        console2.log("patched: debt after liquidation");
        console2.log(router.debt(BORROWER));
    }

    /// The patched lookup resolves the Chain B market from the borrowed asset and matches the
    /// stored position; the Chain A lToken carried in the payload plays no part any more.
    function test_patched_successHandlerFindsChainBBorrow() public {
        ERC20Mini collateral = new ERC20Mini();
        LendStorage store = new LendStorage();
        CrossChainRouter router = new CrossChainRouter(store, collateral, CHAIN_B_LTOKEN, BORROWED);
        store.setUnderlying(CHAIN_B_LTOKEN, BORROWED);

        // Both directions of the market registration are recorded.
        assertEq(store.lTokenToUnderlying(CHAIN_B_LTOKEN), BORROWED, "lToken -> underlying");
        assertEq(store.underlyingTolToken(BORROWED), CHAIN_B_LTOKEN, "underlying -> lToken");
        // The Chain A lToken (Chain B lToken + 1 in this model) is still unknown on Chain B.
        assertEq(store.lTokenToUnderlying(address(uint160(CHAIN_B_LTOKEN) + 1)), address(0), "chain A lToken unmapped");

        router.seed(BORROWER, 1000 ether, 800 ether);
        (bool found, uint256 index) =
            router.findCrossChainCollateral(BORROWER, BORROWED, router.currentEid(), 0, CHAIN_B_LTOKEN, BORROWED);
        assertTrue(found, "position found by Chain B lToken");
        assertEq(index, 0, "index");

        router.liquidate(BORROWER);
        assertEq(collateral.balanceOf(address(this)), 1000 ether, "liquidator got the collateral");
        assertEq(router.debt(BORROWER), 0, "debt repaid");
        assertTrue(router.repaymentApplied(), "repayment applied");

        // A borrower with no position cannot be liquidated (unchanged behaviour).
        vm.expectRevert();
        router.liquidate(address(0xCAFE));
    }
}

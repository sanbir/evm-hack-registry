// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter._checkLiquidationValid
// passes 0 instead of payload.amount as borrowAmount, the Sherlock recommendation for H-22 / issue 930.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/58391-h-22-the-liquidation-validation-logic-is-wrong-sherlock-lend.sol";

// Patch verification for finding 58391 (LEND H-22: the seize size is checked as extra borrow).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58391-h-22-the-liquidation-validation-logic-is-wrong-sherlock-lend_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58391PatchTest is Test {
    address constant BORROWER = address(0xB0BB0B);

    /// Same attack, patched router: the healthy 80/100 account is not liquidatable, so the
    /// liquidation reverts and no collateral moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CollToken coll = e.coll();
        CrossChainRouter router = e.router();

        vm.expectRevert(bytes("not liquidatable"));
        e.run();

        assertEq(coll.balanceOf(address(e)), 0, "liquidator got nothing");
        assertEq(coll.balanceOf(address(router)), 100 ether, "router keeps all 100 collateral");
        assertEq(router.seized(), 0, "nothing seized");
        (uint256 b, uint256 c) = e.lendStorage().users(e.borrower());
        assertEq(b, 80 ether, "borrow");
        assertEq(c, 100 ether, "collateral");
    }

    /// The router still liquidates an account that is really underwater: 120 owed against 100.
    function test_patched_underwaterAccountStillLiquidated() public {
        (LendStorage store, CollToken coll, LToken lToken, CrossChainRouter router) = _deploy();
        store.setUser(BORROWER, 120 ether, 100 ether);

        router.executeLiquidation(LZPayload({sender: BORROWER, destlToken: address(lToken), amount: 30 ether}));

        assertFalse(router.wasHealthy(), "120 > 100: underwater");
        assertEq(router.seized(), 30 ether, "30 seized");
        assertEq(coll.balanceOf(address(this)), 30 ether, "liquidator received 30");
        assertEq(coll.balanceOf(address(router)), 70 ether, "70 left");
    }

    /// The decision depends only on the stored debt and collateral, not on the seize size:
    /// at 100/100 any seize size is refused, at 101/100 a liquidation goes through.
    function test_patched_seizeSizeDoesNotChangeTheDecision() public {
        (LendStorage store,, LToken lToken, CrossChainRouter router) = _deploy();
        store.setUser(BORROWER, 100 ether, 100 ether);

        vm.expectRevert(bytes("not liquidatable"));
        router.executeLiquidation(LZPayload({sender: BORROWER, destlToken: address(lToken), amount: 1 ether}));
        vm.expectRevert(bytes("not liquidatable"));
        router.executeLiquidation(LZPayload({sender: BORROWER, destlToken: address(lToken), amount: 99 ether}));

        store.setUser(BORROWER, 101 ether, 100 ether);
        router.executeLiquidation(LZPayload({sender: BORROWER, destlToken: address(lToken), amount: 1 ether}));
        assertEq(router.seized(), 1 ether, "liquidation of a 101/100 account goes through");
    }

    function _deploy() internal returns (LendStorage store, CollToken coll, LToken lToken, CrossChainRouter router) {
        store = new LendStorage();
        coll = new CollToken();
        lToken = new LToken();
        router = new CrossChainRouter(store, coll, lToken);
        coll.mint(address(router), 100 ether);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter.handleLiquidationSuccess
// no longer passes destEid 0 to the exact-match finder. It loads the user's rows with
// LendStorage.getCrossChainCollaterals and matches on the fields it knows (srcEid, the borrowed
// lToken and the source token), as Sherlock issue 328 recommends. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/58394-h-25-incorrect-desteid-value-in-handleliquidationsuccess-pr.sol";

// Patch verification for finding 58394 (LEND H-25, _handleLiquidationSuccess searches with destEid 0).
// The control (the escrow gets stuck on the original code) is the PoC's own test,
// test/58394-h-25-incorrect-desteid-value-in-handleliquidationsuccess-pr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58394PatchTest is Test {
    address internal constant BORROWER = address(0xB0B0);
    address internal constant LTOKEN = address(0x1701);
    address internal constant UNDERLYING = address(0xA55E7);
    uint256 internal constant ESCROW = 500e18;

    function _row(uint256 srcEid, uint256 destEid, address srcToken) internal pure returns (LendStorage.Borrow memory) {
        return LendStorage.Borrow({
            srcEid: srcEid, destEid: destEid, principle: ESCROW, borrowedlToken: LTOKEN, srcToken: srcToken
        });
    }

    function _payload(address liquidator, address srcToken) internal pure returns (CrossChainRouter.Payload memory) {
        return CrossChainRouter.Payload({
            amount: ESCROW, sender: BORROWER, destlToken: LTOKEN, liquidator: liquidator, srcToken: srcToken
        });
    }

    /// Same run, patched router: the first liquidation-success message finds the row stored
    /// at destEid 2 and pays the liquidator, so the exploit's check that it reverted fails and
    /// the run is rolled back. Replaying the same state, the escrow reaches the liquidator.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Usd usd = e.usd();
        CrossChainRouter router = e.router();
        LendStorage store = e.store();

        vm.expectRevert(bytes("first liquidation reverts"));
        e.run();

        assertEq(usd.balanceOf(address(router)), 0, "rolled back: nothing escrowed, nothing stuck");
        assertEq(usd.balanceOf(address(this)), 0, "rolled back: nothing paid");

        // The state the exploit builds: row at srcEid 101 / destEid 2, 500 escrowed in the router.
        store.setUnderlying(LTOKEN, UNDERLYING);
        store.add(BORROWER, UNDERLYING, _row(101, 2, UNDERLYING));
        router.escrow(ESCROW);
        assertEq(usd.balanceOf(address(router)), ESCROW, "500 escrowed");

        // The success message that reverted twice on the original code now completes.
        router.handleLiquidationSuccess(_payload(address(this), UNDERLYING));
        assertEq(usd.balanceOf(address(this)), ESCROW, "liquidator paid 500");
        assertEq(usd.balanceOf(address(router)), 0, "nothing stuck in the router");
        console2.log("patched: liquidator paid", usd.balanceOf(address(this)));
        console2.log("patched: left in router", usd.balanceOf(address(router)));
    }

    /// The patched lookup still checks the fields it knows: it picks the right row among
    /// several, rejects a payload whose source token matches no row, and a repeated success
    /// message cannot pay out an escrow that is no longer there.
    function test_patched_successMatchesKnownFieldsOnly() public {
        Usd usd = new Usd();
        LendStorage store = new LendStorage();
        CrossChainRouter router = new CrossChainRouter(store, usd, 101);
        address otherToken = address(0xBEEF);
        address liquidator = address(0x1111);
        store.setUnderlying(LTOKEN, UNDERLYING);
        // A row for another source chain, then the real row (destEid 2).
        store.add(BORROWER, UNDERLYING, _row(7, 2, UNDERLYING));
        store.add(BORROWER, UNDERLYING, _row(101, 2, UNDERLYING));
        router.escrow(ESCROW);

        // No row has this source token: the success handler still refuses.
        vm.expectRevert(bytes("Borrow position not found"));
        router.handleLiquidationSuccess(_payload(liquidator, otherToken));
        assertEq(usd.balanceOf(address(router)), ESCROW, "escrow untouched");

        // The matching row (second in the list) is found and the escrow is paid out.
        router.handleLiquidationSuccess(_payload(liquidator, UNDERLYING));
        assertEq(usd.balanceOf(liquidator), ESCROW, "liquidator paid 500");
        assertEq(usd.balanceOf(address(router)), 0, "router empty");

        // A second delivery has nothing left to pay: the transfer underflows and reverts.
        vm.expectRevert();
        router.handleLiquidationSuccess(_payload(liquidator, UNDERLYING));
        assertEq(usd.balanceOf(liquidator), ESCROW, "paid once");

        // Same result as the PoC's own fixed path that is told destEid 2.
        router.escrow(ESCROW);
        router.handleLiquidationSuccessFixed(_payload(liquidator, UNDERLYING), 2);
        assertEq(usd.balanceOf(liquidator), 2 * ESCROW, "control path agrees");
    }
}

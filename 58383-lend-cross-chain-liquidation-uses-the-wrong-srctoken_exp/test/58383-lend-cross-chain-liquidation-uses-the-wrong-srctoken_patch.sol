// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CrossChainRouter._handleLiquidationSuccess
// translates payload.srcToken (Chain B's borrowed token) to the Chain A token with
// LendStorage.crossChainAssetMap before calling findCrossChainCollateral. LendStorage gains that map
// (LEND's real LendStorage has it). Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/58383-lend-cross-chain-liquidation-uses-the-wrong-srctoken.sol";

// Patch verification for finding 58383 (LEND H-14, cross-chain liquidation uses the wrong srcToken).
// The control (the settlement reverts and the seized collateral gets no debt relief on the original
// code) is the PoC's own test, test/58383-lend-cross-chain-liquidation-uses-the-wrong-srctoken_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58383PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant BORROWER = address(0xB0110);
    address internal constant LIQUIDATOR = address(0x11700);
    address internal constant DEST_LTOKEN = address(0x1D57);
    uint32 internal constant EID_CURRENT = 2;
    uint256 internal constant DEBT = 1000e18;

    /// Same run, patched router: the settlement with the pipeline's payload (srcToken = Chain B's
    /// token) now finds the borrow and clears the debt. run() then reaches its positive-control call,
    /// which passes Chain A's token directly; the fixed lookup expects Chain B's token, so that call
    /// reverts and the whole run is rolled back. The same settlement, replayed step by step, clears
    /// the 1000e18 debt together with the 1000e18 seize.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("Borrow position not found"));
        e.run();

        // Rolled back: nothing parked at SINK, no flags recorded.
        assertEq(e.coll().balanceOf(SINK), 0, "nothing stuck at sink");
        assertFalse(e.buggyReverted(), "rolled back");
        assertEq(e.profit(), 0, "no loss recorded");

        // Replay the run's steps on the patched contracts deployed by the same Exploit.
        LendStorage store = e.store();
        CrossChainRouter router = e.router();
        address usdcA = address(e.usdcA());
        address usdcB = address(e.usdcB());
        _recordBorrow(store, usdcA, usdcB);

        // Chain A seize, as in run().
        e.coll().mint(BORROWER, DEBT);
        e.coll().seize(BORROWER, SINK, DEBT);

        // The payload the liquidation pipeline produces: srcToken = Chain B's borrowed token.
        router._handleLiquidationSuccess(_payload(usdcB));

        assertEq(_debt(store, usdcB), 0, "debt cleared by the settlement");
        assertEq(e.coll().balanceOf(SINK), DEBT, "the seize now comes with debt relief");
        emit log_named_uint("seized_collateral_wei", e.coll().balanceOf(SINK));
        emit log_named_uint("debt_after_patched_settlement", _debt(store, usdcB));
    }

    /// The patched lookup: the record still stores Chain A's token as srcToken, the map pairs it with
    /// Chain B's token, and a partial liquidation repays only the liquidated amount.
    function test_patched_partialLiquidationRepaysMatchedBorrow() public {
        Exploit e = new Exploit();
        LendStorage store = e.store();
        CrossChainRouter router = e.router();
        address usdcA = address(e.usdcA());
        address usdcB = address(e.usdcB());
        _recordBorrow(store, usdcA, usdcB);

        assertEq(store.crossChainAssetMap(usdcB, EID_CURRENT), usdcA, "Chain B token pairs with Chain A token");
        (bool found, uint256 index) = store.findCrossChainCollateral(BORROWER, usdcB, EID_CURRENT, 0, DEST_LTOKEN, usdcA);
        assertTrue(found, "record keyed by the Chain A token");
        assertEq(index, 0);

        CrossChainRouter.LZPayload memory p = _payload(usdcB);
        p.amount = 400e18;
        router._handleLiquidationSuccess(p);
        assertEq(_debt(store, usdcB), 600e18, "400 repaid, 600 left");

        p.amount = 600e18;
        router._handleLiquidationSuccess(p);
        assertEq(_debt(store, usdcB), 0, "fully repaid");

        // A borrower with no cross-chain borrow still cannot be settled.
        p.sender = address(0xCAFE);
        vm.expectRevert(bytes("Borrow position not found"));
        router._handleLiquidationSuccess(p);
    }

    function _recordBorrow(LendStorage store, address usdcA, address usdcB) internal {
        store.setLTokenToUnderlying(DEST_LTOKEN, usdcB);
        store.addCrossChainCollateral(
            BORROWER,
            usdcB,
            LendStorage.Borrow({
                srcEid: EID_CURRENT,
                destEid: 0,
                principle: DEBT,
                borrowIndex: 1e18,
                borrowedlToken: DEST_LTOKEN,
                srcToken: usdcA
            })
        );
    }

    function _payload(address srcToken) internal pure returns (CrossChainRouter.LZPayload memory) {
        return CrossChainRouter.LZPayload({
            sender: BORROWER,
            destlToken: DEST_LTOKEN,
            srcToken: srcToken,
            amount: DEBT,
            liquidator: LIQUIDATOR
        });
    }

    function _debt(LendStorage store, address usdcB) internal view returns (uint256) {
        LendStorage.Borrow[] memory a = store.getCrossChainCollaterals(BORROWER, usdcB);
        return a.length == 0 ? 0 : a[0].principle;
    }
}

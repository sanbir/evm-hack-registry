// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _executeLiquidationCore puts
// params.repayAmount into the payload's unused `collateral` field next to seizeTokens, and
// _handleLiquidationExecute sends that repay amount back to Chain B instead of reusing
// payload.amount (seizeTokens). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the liquidation it runs.
import "../patch/src/test/58388-lend-cross-chain-liquidation-reduces-debt-by-collateral-seized.sol";

// Patch verification for finding 58388 (Lend H-19: cross-chain liquidation reduces debt by
// the collateral seized). The control (the bug on the original code) is the PoC's own test,
// test/58388-lend-cross-chain-liquidation-reduces-debt-by-collateral-seized_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58388PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant BORROWER = 0x000000000000000000000000000000000000b0b0;
    address internal constant POOL = 0x0000000000000000000000000000000000000901;

    function _principle(Exploit e) internal view returns (uint256) {
        LendStorage.Borrow[] memory bs = e.lendStorage().getCrossChainCollaterals(BORROWER, address(e.underlying()));
        return bs[0].principle;
    }

    function _params(Exploit e, uint256 repayAmount) internal view returns (LendStorage.LiquidationParams memory) {
        return LendStorage.LiquidationParams({
            borrower: BORROWER,
            repayAmount: repayAmount,
            srcEid: e.SRC_EID(),
            lTokenToSeize: address(e.lSEIZE()),
            borrowedAsset: address(e.underlying()),
            storedBorrowIndex: 1e18,
            borrowPrinciple: e.BORROW_PRINCIPLE(),
            borrowedlToken: address(e.lBORROW())
        });
    }

    /// Same attack, patched router: the debt is cut by the 500e18 repaid, not the 540e18
    /// seized, so the run's own check that debt fell by seizeTokens reverts and no
    /// mis-accounting is recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(_principle(e), 1000e18, "setup: debt principle");

        vm.expectRevert(bytes("debt not reduced by seize amount"));
        e.run();

        assertEq(_principle(e), 1000e18, "debt untouched (run rolled back)");
        assertEq(e.sink().balanceOf(SINK), 0, "no mis-accounting marked");
        assertEq(e.errorMagnitude(), 0, "no error magnitude");
        assertEq(e.underlying().balanceOf(POOL), 0, "nothing pulled");
    }

    /// The same 500e18 cross-chain liquidation, driven by an honest liquidator, completes on
    /// the patched router: debt falls by exactly the 500e18 repaid, the liquidator pays
    /// 500e18, and the seize side still moves 540e18 of collateral (protocol 2.8%).
    function test_patched_liquidationRepaysRepayAmount() public {
        Exploit e = new Exploit();
        MiniToken usd = e.underlying();
        address lB = address(e.lBORROW());
        LendStorage s = e.lendStorage();

        usd.mint(address(this), 500e18);
        usd.approve(address(e.coreRouter()), type(uint256).max);

        e.router().executeLiquidation(_params(e, 500e18));

        emit log_named_uint("debt after", _principle(e));
        assertEq(_principle(e), 500e18, "debt reduced by repayAmount (500e18)");
        assertEq(usd.balanceOf(POOL), 500e18, "liquidator paid 500e18");
        assertEq(usd.balanceOf(address(this)), 0, "liquidator spent exactly 500e18");
        // Seize hop unchanged: 540e18 collateral moved, 2.8% protocol share.
        assertEq(s.totalInvestment(BORROWER, lB), 2000e18 - 540e18, "borrower collateral -540e18");
        assertEq(s.protocolReward(lB), 15.12e18, "protocol seize share");
        assertEq(s.totalInvestment(address(this), lB), 524.88e18, "liquidator collateral share");
    }

    /// Liquidating the full 1000e18 debt closes it on the patched router. On the original
    /// code the return hop carries seizeTokens = 1080e18 > 1000e18 owed, so the same call
    /// reverts with "Repay amount exceeds borrow".
    function test_patched_fullLiquidationRepaysWholeDebt() public {
        Exploit e = new Exploit();
        MiniToken usd = e.underlying();

        usd.mint(address(this), 1000e18);
        usd.approve(address(e.coreRouter()), type(uint256).max);

        e.router().executeLiquidation(_params(e, 1000e18));

        assertEq(usd.balanceOf(POOL), 1000e18, "liquidator repaid the whole debt");
        assertEq(e.lendStorage().totalInvestment(BORROWER, address(e.lBORROW())), 2000e18 - 1080e18, "1080e18 seized");
    }
}

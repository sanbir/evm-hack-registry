// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter.repayBorrowInternal()
// updates the same-chain borrowBalance slot only when _isSameChain is true, as the Sherlock
// finding recommends. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/58393-lend-cross-chain-repayment-updates-the-wrong-borrow-balance.sol";

// Patch verification for finding 58393 (Lend: cross-chain repayment updates the wrong
// borrow balance). The control (the same-chain debt is erased on the original code) is the
// PoC's own test, test/58393-lend-cross-chain-repayment-updates-the-wrong-borrow-balance_exp.sol.
//
// Run offline: forge test --offline -vv
contract CrossChainRepayPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant BORROWER = address(0xB0B);

    MockERC20 internal token;
    LTokenDouble internal lToken;
    LendStorage internal lendStorage;
    CoreRouter internal coreRouter;

    /// Same attack, patched CoreRouter: the cross-chain repay no longer deletes the
    /// same-chain slot, so the Exploit's own check `sameChainDebtAfter == 0` fails and
    /// run() reverts. Nothing is erased and no loss is booked on the SINK marker.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 t = e.token();

        vm.expectRevert(bytes("same-chain debt not erased"));
        e.run();

        assertEq(e.erasedDebt(), 0, "no same-chain debt erased");
        assertEq(t.balanceOf(SINK), 0, "no loss realized on the SINK marker");
    }

    /// The attack's steps replayed without the Exploit's final assertion: the same
    /// 100e18 cross-chain repayment goes through, and the borrower's 100e18 same-chain
    /// debt survives it.
    function test_patched_crossChainRepayKeepsSameChainDebt() public {
        _deploy(address(this)); // this test plays the CrossChainRouter
        lendStorage.updateBorrowBalance(BORROWER, address(lToken), 100e18, 1e18);
        lendStorage.addCrossChainBorrow(BORROWER, address(token), _crossChainBorrow(100e18));

        token.mint(address(this), 100e18);
        token.approve(address(coreRouter), type(uint256).max);
        coreRouter.repayCrossChainLiquidation(BORROWER, address(this), type(uint256).max, address(lToken));

        // The repayment really settled 100e18 of cross-chain debt on the lToken...
        assertEq(token.balanceOf(address(lToken)), 100e18, "cross-chain repay paid into the lToken");
        assertEq(token.balanceOf(address(this)), 0, "liquidator paid the full cross-chain debt");
        // ...and left the unrelated same-chain debt untouched.
        assertEq(lendStorage.borrowWithInterestSame(BORROWER, address(lToken)), 100e18, "same-chain debt intact");
    }

    /// A same-chain repay still updates the borrowBalance slot: a partial repay lowers
    /// it, a full repay clears it.
    function test_patched_sameChainRepayStillUpdatesBalance() public {
        _deploy(address(0xCCC));
        lendStorage.updateBorrowBalance(address(this), address(lToken), 100e18, 1e18);
        token.mint(address(this), 100e18);
        token.approve(address(coreRouter), type(uint256).max);

        coreRouter.repayBorrow(40e18, address(lToken));
        assertEq(lendStorage.borrowWithInterestSame(address(this), address(lToken)), 60e18, "partial repay");

        coreRouter.repayBorrow(type(uint256).max, address(lToken));
        assertEq(lendStorage.borrowWithInterestSame(address(this), address(lToken)), 0, "full repay clears");
        assertEq(token.balanceOf(address(lToken)), 100e18, "both repayments reached the lToken");
        assertEq(token.balanceOf(address(this)), 0, "borrower paid 100e18 in total");
    }

    function _deploy(address crossChainRouter) internal {
        token = new MockERC20();
        lToken = new LTokenDouble(IERC20(address(token)));
        lendStorage = new LendStorage(1);
        coreRouter = new CoreRouter(lendStorage, crossChainRouter);
        lendStorage.setLTokenToUnderlying(address(lToken), address(token));
        lendStorage.setAuthorizedContract(address(coreRouter), true);
        lendStorage.setAuthorizedContract(address(this), true);
    }

    function _crossChainBorrow(uint256 principle) internal view returns (LendStorage.Borrow memory) {
        return LendStorage.Borrow({
            srcEid: 1,
            destEid: 2,
            principle: principle,
            borrowIndex: 1e18,
            borrowedlToken: address(lToken),
            srcToken: address(token)
        });
    }
}

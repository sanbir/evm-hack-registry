// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): _processInternalTrades takes the
// basket's totalValue and subtracts the USD value of the swap fee it charges, the fix Cove
// shipped for this finding (commit c394cfc, "fix(PASHOV-H01)"). Everything else is the
// vulnerable file unchanged, including the Exploit and the rebalance it proposes.
import "../patch/src/test/57953-h-01-incorrect-basket-usd-value-will-cause-incorrect-results.sol";

// Patch verification for finding 57953 (stale basket USD value in proposeRebalance).
// The control (the stale check accepts the over-deviated rebalance on the original code) is
// the PoC's own test, test/57953-h-01-incorrect-basket-usd-value-will-cause-incorrect-results_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57953PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant FROM_BASKET = address(0xB001);
    address internal constant TO_BASKET = address(0xB002);

    /// Same attack, patched code: the deviation check divides by the fee-adjusted $9,995,
    /// asset A's weight is 55.03% (> 5% off its 50% target) and proposeRebalance reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BasketManagerUtils mgr = e.mgr();
        address b = address(e.tokenB());
        address c = address(e.tokenC());

        vm.expectRevert(BasketManagerUtils.TargetWeightsNotMet.selector);
        e.run();

        // The over-deviated rebalance was rejected: no trade settled, no fee taken,
        // no drift recorded.
        assertFalse(e.metStale(), "rebalance not accepted");
        assertEq(e.totalFees(), 0, "no fees charged");
        assertEq(e.marker().balanceOf(SINK), 0, "no drift at sink");
        assertEq(mgr.ledger(FROM_BASKET, b), 3000e18, "fromBasket B untouched");
        assertEq(mgr.ledger(FROM_BASKET, c), 1500e18, "fromBasket C untouched");
        assertEq(mgr.ledger(TO_BASKET, c), 1000e18, "toBasket C untouched");
        assertEq(mgr.collectedSwapFees(b), 0, "no B fee collected");
        assertEq(mgr.collectedSwapFees(c), 0, "no C fee collected");
    }

    /// An honest rebalance whose fee-adjusted weights are within the bound still goes
    /// through, settles the trade and collects the fees.
    function test_patched_inBoundsRebalanceStillAccepted() public {
        (BasketManagerUtils mgr, MiniToken a, MiniToken b, MiniToken c) = _deploy(100, 5000e18, 3500e18, 1500e18);

        (bool met, bool metCorrected, uint256 totalFees, uint256 drift) = mgr.proposeRebalance(_trade(b, c));

        assertTrue(met, "in-bounds rebalance accepted");
        assertTrue(metCorrected, "both checks agree");
        assertEq(totalFees, 10e18, "5 B + 5 C fees");
        assertEq(drift, 5e18, "fromBasket lost $5");
        assertEq(mgr.ledger(FROM_BASKET, address(a)), 5000e18, "A unchanged");
        assertEq(mgr.ledger(FROM_BASKET, address(b)), 2500e18, "B sold");
        assertEq(mgr.ledger(FROM_BASKET, address(c)), 2495e18, "C bought net of fee");
        assertEq(mgr.ledger(TO_BASKET, address(b)), 995e18, "toBasket B net of fee");
        assertEq(mgr.collectedSwapFees(address(b)), 5e18, "B fee collected");
        assertEq(mgr.collectedSwapFees(address(c)), 5e18, "C fee collected");
    }

    /// With no swap fee the total value does not change, so the PoC's own balances
    /// (A exactly 5% over target) still pass at the boundary, as before the patch.
    function test_patched_noFeeBoundaryStillAccepted() public {
        (BasketManagerUtils mgr,, MiniToken b, MiniToken c) = _deploy(0, 5500e18, 3000e18, 1500e18);

        (bool met,, uint256 totalFees,) = mgr.proposeRebalance(_trade(b, c));

        assertTrue(met, "boundary rebalance accepted without fees");
        assertEq(totalFees, 0, "no fees");
        assertEq(mgr.ledger(FROM_BASKET, address(c)), 2500e18, "full 1000 C received");
    }

    function _deploy(uint256 swapFee, uint256 amtA, uint256 amtB, uint256 amtC)
        internal
        returns (BasketManagerUtils mgr, MiniToken a, MiniToken b, MiniToken c)
    {
        a = new MiniToken("A", "A");
        b = new MiniToken("B", "B");
        c = new MiniToken("C", "C");
        mgr = new BasketManagerUtils();

        address[] memory assets = new address[](3);
        assets[0] = address(a);
        assets[1] = address(b);
        assets[2] = address(c);
        uint256[] memory prices = new uint256[](3);
        prices[0] = 1e18;
        prices[1] = 1e18;
        prices[2] = 1e18;
        uint256[] memory targets = new uint256[](3);
        targets[0] = 0.5e18;
        targets[1] = 0.25e18;
        targets[2] = 0.25e18;
        mgr.init(assets, prices, targets, swapFee, FROM_BASKET, TO_BASKET);

        _fund(mgr, FROM_BASKET, a, amtA);
        _fund(mgr, FROM_BASKET, b, amtB);
        _fund(mgr, FROM_BASKET, c, amtC);
        _fund(mgr, TO_BASKET, c, 1000e18);
    }

    function _fund(BasketManagerUtils mgr, address basket, MiniToken token, uint256 amount) internal {
        token.mint(address(this), amount);
        token.approve(address(mgr), type(uint256).max);
        mgr.deposit(basket, address(token), amount);
    }

    function _trade(MiniToken sell, MiniToken buy) internal pure returns (BasketManagerUtils.InternalTrade memory) {
        return BasketManagerUtils.InternalTrade({
            fromBasket: FROM_BASKET,
            sellToken: address(sell),
            buyToken: address(buy),
            toBasket: TO_BASKET,
            sellAmount: 1000e18,
            buyAmount: 1000e18
        });
    }
}

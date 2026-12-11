// SPDX-License-Identifier: MIT
pragma solidity ^0.8.23;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CoreRouter.redeem() scales each
// claim by CoreRouter's actual LToken share balance over the total it owes its suppliers
// (LendStorage now keeps that total), so a liquidation of CoreRouter is shared pro-rata
// instead of landing on the last redeemer. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import {
    Exploit,
    CoreRouter,
    LToken,
    LendStorage,
    MockToken,
    User
} from "../patch/src/test/58386-lend-liquidating-corerouter-can-cause-excess-borrower-loss.sol";

// Patch verification for finding 58386 (Lend V2 H-17: a liquidated CoreRouter overpays early
// redeemers and strands the last one). The control (the harm on the original code) is the
// PoC's own test, test/58386-lend-liquidating-corerouter-can-cause-excess-borrower-loss_exp.sol.
//
// Run offline: forge test --offline -vv
contract LiquidatedCoreRouterPatchTest is Test {
    uint256 internal constant SUPPLY_EACH = 1000e18;
    uint256 internal constant SEIZED = 500e18;
    address internal constant LIQUIDATOR = address(0xBEEF);

    /// Same run, patched CoreRouter: the first redeemer is no longer paid the full 1000 after
    /// the liquidation, so the run's own `require(firstRedeemerReceived == SUPPLY_EACH)` reverts
    /// and everything is rolled back. Replaying the liquidation afterwards, the honest user can
    /// still redeem and gets the pro-rata 750, not 0.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken token = e.token();
        LToken lToken = e.lToken();
        LendStorage ls = e.lendStorage();
        CoreRouter router = e.vuln();
        User honest = e.honest();
        address payable lt = payable(address(lToken));

        vm.expectRevert(bytes("first redeemer not paid in full"));
        e.run();

        // Nothing moved: the pool keeps its 2000 underlying, CoreRouter its 2000 shares.
        assertEq(token.balanceOf(lt), 2 * SUPPLY_EACH, "pool intact");
        assertEq(token.balanceOf(address(e)), 0, "first redeemer took nothing");
        assertEq(lToken.balanceOf(address(router)), 2 * SUPPLY_EACH, "router shares intact");
        assertEq(ls.totalInvestment(address(honest), lt), SUPPLY_EACH, "honest claim intact");
        assertFalse(e.lastRedeemerFailed(), "no stranded redeemer recorded");

        // The same liquidation, then the honest user redeems: paid 1000 * 1500 / 2000 = 750.
        lToken.liquidateSeize(address(router), LIQUIDATOR, SEIZED);
        assertTrue(honest.tryRedeem(SUPPLY_EACH, lt), "honest redeem succeeds");
        assertEq(token.balanceOf(address(honest)), 750e18, "honest user gets the pro-rata 750");
        assertEq(ls.totalInvestment(address(honest), lt), 0, "honest claim settled");
        emit log_named_uint("honest user received after liquidation", token.balanceOf(address(honest)));
    }

    /// The vulnerable order (first redeemer, then last redeemer) after the same 500-share
    /// liquidation: both are paid 750, the 500 loss is split evenly and nobody is stranded.
    function test_patched_liquidationLossSharedProRata() public {
        (MockToken token, LToken lToken, LendStorage ls, CoreRouter router) = _deploy();
        address payable lt = payable(address(lToken));
        User first = new User(router);
        User last = new User(router);
        _supply(token, lToken, ls, router, first, last);

        lToken.liquidateSeize(address(router), LIQUIDATOR, SEIZED);

        assertTrue(first.tryRedeem(SUPPLY_EACH, lt), "first redeem succeeds");
        assertTrue(last.tryRedeem(SUPPLY_EACH, lt), "last redeem succeeds");
        assertEq(token.balanceOf(address(first)), 750e18, "first redeemer: 750");
        assertEq(token.balanceOf(address(last)), 750e18, "last redeemer: 750, not 0");
        assertEq(lToken.balanceOf(address(router)), 0, "router shares fully used");
        assertEq(ls.totalSupplied(lt), 0, "no claims left");
        assertEq(token.balanceOf(lt), SEIZED, "pool keeps only the liquidator's 500");
        emit log_named_uint("first redeemer received", token.balanceOf(address(first)));
        emit log_named_uint("last redeemer received", token.balanceOf(address(last)));
    }

    /// Without a liquidation the patched redeem pays in full, including partial redeems.
    function test_patched_fullRedeemWithoutLiquidation() public {
        (MockToken token, LToken lToken, LendStorage ls, CoreRouter router) = _deploy();
        address payable lt = payable(address(lToken));
        User a = new User(router);
        User b = new User(router);
        _supply(token, lToken, ls, router, a, b);

        assertTrue(a.tryRedeem(400e18, lt), "partial redeem");
        assertEq(token.balanceOf(address(a)), 400e18, "400 paid 1:1");
        assertEq(ls.totalInvestment(address(a), lt), 600e18, "600 left on record");
        assertTrue(b.tryRedeem(SUPPLY_EACH, lt), "full redeem");
        assertTrue(a.tryRedeem(600e18, lt), "rest of a's claim");
        assertEq(token.balanceOf(address(a)), SUPPLY_EACH, "a got 1000");
        assertEq(token.balanceOf(address(b)), SUPPLY_EACH, "b got 1000");
        assertEq(lToken.balanceOf(address(router)), 0, "router shares fully redeemed");
        assertEq(ls.totalSupplied(lt), 0, "total owed back to 0");
        assertFalse(a.tryRedeem(1, lt), "cannot redeem past the record");
    }

    function _deploy() internal returns (MockToken token, LToken lToken, LendStorage ls, CoreRouter router) {
        token = new MockToken();
        lToken = new LToken(token);
        ls = new LendStorage();
        router = new CoreRouter(address(ls));
        ls.setUnderlying(address(lToken), address(token));
    }

    /// Mirrors the Exploit's constructor: two suppliers of 1000 each, pooled in CoreRouter.
    function _supply(MockToken token, LToken lToken, LendStorage ls, CoreRouter router, User u1, User u2) internal {
        token.mint(address(lToken), 2 * SUPPLY_EACH);
        lToken.mintShares(address(router), 2 * SUPPLY_EACH);
        ls.seedInvestment(address(u1), address(lToken), SUPPLY_EACH);
        ls.seedInvestment(address(u2), address(lToken), SUPPLY_EACH);
        assertEq(ls.totalSupplied(address(lToken)), 2 * SUPPLY_EACH, "total owed tracked");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GachaTickets.purchase
// takes minOut from the buyer instead of 95% of getAmountOut on the reserves read
// inside _swap (Pashov H-01 recommendation). Victim.buy now forwards the buyer's
// pre-trade minimum (Exploit.statedMin, 86,127) as minOut. GachaFixed is unchanged.
import "../patch/src/test/53302-h-01-swap-is-vulnerable-to-sandwich-attacks-pashov-audit-gr.sol";

// Patch verification for finding 53302 (Gacha H-01, spot-price slippage floor).
// The control (the sandwich succeeds on the original code) is the PoC's own test,
// test/53302-h-01-swap-is-vulnerable-to-sandwich-attacks-pashov-audit-gr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53302PatchTest is Test {
    uint256 constant RESERVE = 1_000_000;
    uint256 constant COST = 100_000;
    uint256 constant ATTACK_IN = 500_000;
    uint256 constant STATED_MIN = 86_127;
    uint256 constant FAIR_FILL = 90_661;

    /// Same attack, patched GachaTickets: the buyer's purchase carries the minimum quoted
    /// before the front-run (86,127 MEME). After the 500,000 PAY front-run the swap would
    /// pay 41,591, so the router rejects it and the whole run (including the front-run
    /// swap) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MiniToken pay = exploit.pay();
        MiniToken meme = exploit.meme();
        Pair pair = exploit.pair();
        GachaTickets gacha = exploit.gacha();
        Victim victim = exploit.victim();

        vm.expectRevert(bytes("INSUFFICIENT_OUTPUT"));
        exploit.run();

        assertEq(exploit.profitPaid(), 0, "no profit recorded");
        assertEq(exploit.userGot(), 0, "buyer fill not recorded");
        assertEq(meme.balanceOf(address(victim)), 0, "buyer received no MEME");
        assertEq(pay.balanceOf(address(gacha)), COST, "ticket cost stayed in GachaTickets");
        assertEq(meme.balanceOf(address(gacha)), 0, "no short fill booked");
        assertEq(pay.balanceOf(address(this)), 0, "searcher paid nothing to the caller");
        assertEq(pay.balanceOf(address(exploit)), ATTACK_IN, "searcher PAY unchanged");
        assertEq(pay.balanceOf(address(pair)), RESERVE, "pool PAY unchanged");
        assertEq(meme.balanceOf(address(pair)), RESERVE, "pool MEME unchanged");
    }

    /// The real-world sequence the fix is for: the buyer fixes minOut from a fair
    /// quote before sending, a searcher front-runs with 500,000 PAY, and
    /// purchase(86,127) reverts on INSUFFICIENT_OUTPUT instead of filling 41,591 MEME.
    function test_patched_sandwichedPurchaseRevertsOnMinOut() public {
        (MiniToken pay, MiniToken meme, Router router, GachaTickets gacha) = _pool();
        _movePrice(pay, meme, router);

        uint256 memeBefore = meme.balanceOf(address(this));
        vm.expectRevert(bytes("INSUFFICIENT_OUTPUT"));
        gacha.purchase(STATED_MIN);
        assertEq(meme.balanceOf(address(this)), memeBefore, "patched purchase paid nothing");
        assertEq(pay.balanceOf(address(gacha)), COST, "ticket cost stayed in the patched gacha");
        assertEq(gacha.lastMin(), 0, "floor was never recorded");
    }

    /// An honest purchase at the fair price still works and receives the full quote.
    function test_patched_purchaseAtFairPriceStillWorks() public {
        (, MiniToken meme,, GachaTickets gacha) = _pool();
        uint256 got = gacha.purchase(STATED_MIN);
        assertEq(got, FAIR_FILL, "fair fill");
        assertGe(got, STATED_MIN, "floor respected");
        assertEq(meme.balanceOf(address(this)), FAIR_FILL, "buyer received the fair meme amount");
        assertEq(gacha.lastMin(), STATED_MIN, "buyer-supplied floor recorded");
        assertEq(gacha.lastActual(), FAIR_FILL, "actual fill recorded");
    }

    function _pool() internal returns (MiniToken pay, MiniToken meme, Router router, GachaTickets gacha) {
        pay = new MiniToken("PAY");
        meme = new MiniToken("MEME");
        Pair pair = new Pair(address(pay), address(meme));
        Factory factory = new Factory(address(pair));
        router = new Router(address(pair));
        pair.setRouter(address(router));
        gacha = new GachaTickets(address(router), address(factory), address(pay), address(meme), COST);
        pay.mint(address(this), RESERVE);
        meme.mint(address(this), RESERVE);
        pay.approve(address(pair), RESERVE);
        meme.approve(address(pair), RESERVE);
        pair.seed(RESERVE, RESERVE);
        pay.mint(address(gacha), COST);
    }

    function _movePrice(MiniToken pay, MiniToken meme, Router router) internal {
        pay.mint(address(this), ATTACK_IN);
        pay.approve(address(router), ATTACK_IN);
        address[] memory path = new address[](2);
        path[0] = address(pay);
        path[1] = address(meme);
        router.swapExactTokensForTokens(ATTACK_IN, 0, path, address(this), block.timestamp + 1);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): GachaTickets.swap
// binds getReserves() by token0 before quoting, as Pashov C-01 recommended.
// Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/53301-c-01-incorrect-reserve-order-in-swap-pashov-audit-group-non.sol";

// Patch verification for finding 53301 (incorrect reserve order in swap).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53301-c-01-incorrect-reserve-order-in-swap-pashov-audit-group-non_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53301PatchTest is Test {
    uint256 internal constant COST = 10e18;
    uint256 internal constant PAY_RESERVE = 1000e18;
    uint256 internal constant TOK_RESERVE = 100e18;
    uint256 internal constant WRONG = 90661089388014913158;
    uint256 internal constant FAIR = 987158034397061298;

    /// Same attack, patched GachaTickets: swap sorts the reserves, so the quote
    /// is the fair 0.987. The PoC then fails require(paid == WRONG) and the
    /// whole run rolls back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        Pair pair = e.pair();

        assertEq(token.balanceOf(address(pair)), TOK_RESERVE, "setup: pair holds 100 TIX");
        assertEq(token.balanceOf(address(e)), 0, "setup: buyer holds 0 TIX");

        vm.expectRevert(bytes("wrong out"));
        e.run();

        // The run was rolled back: the buyer received nothing and the pair is intact.
        assertEq(token.balanceOf(address(e)), 0, "buyer still holds 0 TIX");
        assertEq(token.balanceOf(address(pair)), TOK_RESERVE, "pair still holds 100 TIX");
        assertEq(e.paid(), 0, "paid unset after revert");
        console2.log("pair TIX after blocked run", token.balanceOf(address(pair)));
        console2.log("buyer TIX after blocked run", token.balanceOf(address(e)));
    }

    /// An honest buyer calling the patched swap receives the fair constant-product
    /// output, and the existing sorted helper still pays the same amount.
    function test_patched_swapPaysFairOutput() public {
        MockERC20 payment = new MockERC20("Payment", "WETH");
        MockERC20 token = new MockERC20("Ticket", "TIX");
        Pair pair = new Pair(address(payment), address(token), token, PAY_RESERVE, TOK_RESERVE);
        GachaTickets tickets = new GachaTickets(pair, address(payment), token);
        token.mint(address(pair), TOK_RESERVE);

        require(pair.token0() != address(payment), "token0 is ticket");

        uint256 out = tickets.swap(COST);
        uint256 fair = tickets.getAmountOut(COST, PAY_RESERVE, TOK_RESERVE);
        assertEq(fair, FAIR, "fair quote");
        assertEq(out, FAIR, "patched swap pays fair output");
        assertTrue(out != WRONG, "no longer the inverted 90.661 payout");
        assertEq(token.balanceOf(address(this)), FAIR, "buyer received fair TIX");
        assertEq(token.balanceOf(address(pair)), TOK_RESERVE - FAIR, "pair paid only the fair amount");

        uint256 control = tickets.swapSorted(COST, address(tickets));
        assertEq(control, FAIR, "swapSorted still pays fair");
        assertEq(token.balanceOf(address(tickets)), FAIR, "tickets received fair control payout");
        console2.log("patched swap out", out);
        console2.log("fair out", fair);
    }
}

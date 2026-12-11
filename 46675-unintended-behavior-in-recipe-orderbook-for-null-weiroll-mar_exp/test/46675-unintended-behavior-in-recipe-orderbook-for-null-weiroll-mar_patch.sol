// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): RecipeOrderbook.fillLPOrder
// reverts with CannotFillZeroQuantityOrder() when fillAmount is 0, the fix Royco shipped
// in commit 8b0d931d. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/46675-unintended-behavior-in-recipe-orderbook-for-null-weiroll-mar.sol";

// Patch verification for finding 46675 (a zero fill of a null order on a null Weiroll
// market still pulls the requested incentives). The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/46675-unintended-behavior-in-recipe-orderbook-for-null-weiroll-mar_exp.sol.
//
// Run offline: forge test --offline -vv
contract NullWeirollMarketPatchTest is Test {
    address constant LP = 0x2222222222222222222222222222222222222222;

    /// Same attack, patched book: the zero fill of the null order reverts before any
    /// transfer, so the LP receives nothing and the filler keeps its 2000 INC.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 token = exploit.token();
        assertEq(token.balanceOf(address(exploit)), 2000 ether, "setup: filler holds 2000 INC");

        vm.expectRevert(RecipeOrderbook.CannotFillZeroQuantityOrder.selector);
        exploit.run();

        assertEq(token.balanceOf(LP), 0, "LP received nothing");
        assertEq(token.balanceOf(address(exploit)), 2000 ether, "filler keeps all 2000 INC");
        assertEq(exploit.moved(), 0, "nothing recorded as moved");
    }

    /// The patched book still fills a live order: each non-zero fill decrements the
    /// remaining quantity and pays the LP its requested incentive; once the order is
    /// exhausted a zero fill reverts and an over-fill still reverts as before.
    function test_patched_fillLiveOrderStillWorks() public {
        MockERC20 token = new MockERC20();
        RecipeOrderbook book = new RecipeOrderbook(false);

        address[] memory tokens = new address[](1);
        tokens[0] = address(token);
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 10 ether;
        RecipeOrderbook.Order memory order =
            RecipeOrderbook.Order({lp: LP, targetMarketID: 7, tokensRequested: tokens, tokenAmountsRequested: amounts});
        bytes32 orderHash = book.getOrderHash(order);

        // A live order with 100 units remaining (slot 0: orderHashToRemainingQuantity).
        vm.store(address(book), keccak256(abi.encode(orderHash, uint256(0))), bytes32(uint256(100)));
        // Market 7 exists: rewardStyle Upfront (0) packed with inputToken = token (slot 1).
        vm.store(
            address(book), keccak256(abi.encode(uint256(7), uint256(1))), bytes32(uint256(uint160(address(token))) << 8)
        );
        (, address inputToken) = book.marketIDToWeirollMarket(7);
        assertEq(inputToken, address(token), "market 7 created");

        token.mint(address(this), 100 ether);
        token.approve(address(book), type(uint256).max);

        book.fillLPOrder(order, 40);
        assertEq(book.orderHashToRemainingQuantity(orderHash), 60, "remaining after first fill");
        assertEq(token.balanceOf(LP), 10 ether, "LP paid on first fill");

        book.fillLPOrder(order, 60);
        assertEq(book.orderHashToRemainingQuantity(orderHash), 0, "order fully filled");
        assertEq(token.balanceOf(LP), 20 ether, "LP paid on second fill");

        vm.expectRevert(RecipeOrderbook.CannotFillZeroQuantityOrder.selector);
        book.fillLPOrder(order, 0);
        vm.expectRevert(RecipeOrderbook.NotEnoughRemainingQuantity.selector);
        book.fillLPOrder(order, 1);
        assertEq(token.balanceOf(LP), 20 ether, "no pull after the order is exhausted");
        assertEq(token.balanceOf(address(this)), 80 ether, "filler paid exactly two incentives");
    }
}

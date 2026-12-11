// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): IncreaseBook.handleCanceled
// refunds collateralAmount + counterTradeCollateralToReturn, as Pashov's H-04
// recommendation asks. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/58131-h-04-traders-could-lose-assets-when-increasing-counter-trade.sol";

// Patch verification for finding 58131 (gTrade: a canceled counter-trade increase keeps
// the collateral the skew cap set aside). The control (the 400 DAI stays in the book on
// the original code) is the PoC's own test,
// test/58131-h-04-traders-could-lose-assets-when-increasing-counter-trade_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58131PatchTest is Test {
    /// Same run, patched book: the canceled increase refunds all 1,000 DAI, so the
    /// exploit's check that only 600 came back fails and nothing stays in the book.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Dai dai = e.dai();
        IncreaseBook book = e.book();

        vm.expectRevert(bytes("refunded only 600"));
        e.run();

        // The run was rolled back: no DAI is stuck in either book.
        assertEq(dai.balanceOf(address(book)), 0, "book keeps nothing");
        assertEq(dai.balanceOf(address(e.fairBook())), 0, "control book empty");

        // The same canceled increase, outside the exploit's assertions: 1,000 in, 1,000 out.
        address trader = makeAddr("trader");
        dai.mint(trader, 1_000e18);
        vm.startPrank(trader);
        dai.approve(address(book), type(uint256).max);
        uint256 returned = book.executeIncrease(1_000e18);
        vm.stopPrank();
        assertEq(returned, 1_000e18, "full refund");
        assertEq(dai.balanceOf(trader), 1_000e18, "trader whole");
        assertEq(dai.balanceOf(address(book)), 0, "nothing stuck");
        console2.log("patched refund");
        console2.log(returned);
    }

    /// handleCanceled still refunds exactly what it is given: a plain cancel with nothing
    /// set aside returns collateralAmount, and with a set-aside amount it returns the sum.
    function test_patched_cancelRefundsReducedPlusSetAside() public {
        Dai dai = new Dai();
        IncreaseBook book = new IncreaseBook(dai, false);
        address trader = makeAddr("trader");
        dai.mint(address(book), 1_500e18);

        // No counter-trade return: the refund is collateralAmount alone.
        uint256 sent = book.handleCanceled(trader, 500e18, 0);
        assertEq(sent, 500e18, "plain cancel");
        assertEq(dai.balanceOf(trader), 500e18, "trader got 500");

        // Counter-trade return of 400 on top of a reduced 600: 1,000 back, nothing more.
        sent = book.handleCanceled(trader, 600e18, 400e18);
        assertEq(sent, 1_000e18, "reduced add + set-aside");
        assertEq(dai.balanceOf(trader), 1_500e18, "trader got 1,500 in total");
        assertEq(dai.balanceOf(address(book)), 0, "book paid out exactly what it held");

        // The control flag no longer changes the result: both books refund the same.
        IncreaseBook fair = new IncreaseBook(dai, true);
        dai.mint(address(fair), 1_000e18);
        assertEq(fair.handleCanceled(trader, 600e18, 400e18), 1_000e18, "control agrees");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LOB.withdraw subtracts
// balances[msg.sender] before token.transfer, the Check-Effects-Interactions order
// Hanji recorded for MixBytes finding 3. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/56842-potential-read-only-reentrancy-mixbytes-none-xpress-markdown.sol";

// Patch verification for finding 56842 (getTraderBalance stale during withdraw).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56842-potential-read-only-reentrancy-mixbytes-none-xpress-markdown_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56842PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;

    /// Same attack, patched LOB: the callback sees a zero book balance, so the
    /// lender pays nothing and the attacker EOA receives no extra BOOK.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        assertEq(e.bookAfter(), 1_000 ether, "book showed 1000 before the withdraw");
        assertEq(e.staleSeen(), 0, "view already zero inside the callback");
        assertEq(e.borrowed(), 0, "lender did not pay");
        assertEq(e.lenderLeft(), 1_000 ether, "lender keeps 1000");
        assertEq(e.attackerGot(), 0, "attacker got nothing");
        assertEq(Mini(address(e.token())).balanceOf(ATTACKER), 0, "EOA profit");
        assertEq(Mini(address(e.token())).balanceOf(address(e.trader())), 1_000 ether, "honest withdraw only");
        assertEq(e.lob().getTraderBalance(address(e.trader())), 0, "book credit cleared");
    }

    /// An honest trader can still deposit, read the book balance, and withdraw.
    /// The token callback during withdraw sees the already-updated credit.
    function test_patched_depositAndWithdrawStillWork() public {
        Mini token = new Mini();
        LOB lob = new LOB(token);
        HonestTrader trader = new HonestTrader();
        token.mint(address(trader), 1_000 ether);

        trader.deposit(lob, token, 1_000 ether);
        assertEq(lob.getTraderBalance(address(trader)), 1_000 ether, "credited");
        assertEq(token.balanceOf(address(lob)), 1_000 ether, "book holds the deposit");
        assertEq(token.balanceOf(address(trader)), 0, "trader tokens posted");

        trader.withdraw(lob, 400 ether);
        assertEq(trader.seenDuringWithdraw(), 600 ether, "callback sees the remaining credit");
        assertEq(lob.getTraderBalance(address(trader)), 600 ether, "partial withdraw");
        assertEq(token.balanceOf(address(trader)), 400 ether, "tokens returned");

        trader.withdraw(lob, 600 ether);
        assertEq(trader.seenDuringWithdraw(), 0, "callback sees zero after the last withdraw");
        assertEq(lob.getTraderBalance(address(trader)), 0, "book empty");
        assertEq(token.balanceOf(address(trader)), 1_000 ether, "full amount returned");
        assertEq(token.balanceOf(address(lob)), 0, "book holds nothing");
    }
}

contract HonestTrader {
    uint256 public seenDuringWithdraw;
    LOB public book;

    function onTokensReceived(address, uint256) external {
        seenDuringWithdraw = book.getTraderBalance(address(this));
    }

    function deposit(LOB lob, Mini token, uint256 amount) external {
        book = lob;
        token.approve(address(lob), amount);
        lob.deposit(amount);
    }

    function withdraw(LOB lob, uint256 amount) external {
        book = lob;
        lob.withdraw(amount);
    }
}

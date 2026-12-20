// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): LOB.withdraw decreases
// traderBalance before token.transfer, the Checks-Effects-Interactions order MixBytes
// recommended and the client recorded as the fix. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/53805-potential-read-only-reentrancy-mixbytes-none-xpress-protocol.sol";

// Patch verification for finding 53805 (stale getTraderBalance during withdraw).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53805-potential-read-only-reentrancy-mixbytes-none-xpress-protocol_exp.sol.
//
// Run offline: forge test --offline -vv

/// Honest trader used by the functionality test: accepts the token callback and withdraws.
contract HonestTrader {
    function tokensReceived(address, address, uint256) external {}

    function withdraw(LOB lob, uint256 amount) external {
        lob.withdraw(amount);
    }
}

/// Records getTraderBalance during the token callback of a patched withdraw.
contract BalanceProbe {
    LOB public lob;
    uint256 public seen;

    function setLob(LOB lob_) external {
        lob = lob_;
    }

    function tokensReceived(address, address, uint256) external {
        seen = lob.getTraderBalance(address(this));
    }

    function withdraw(uint256 amount) external {
        lob.withdraw(amount);
    }
}

contract Finding53805PatchTest is Test {
    uint256 internal constant N = 1_000 ether;

    /// Same attack, patched LOB: the callback reads 0, the lender sends nothing,
    /// and run() reverts on its check that the trader holds 2000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("got"));
        e.run();

        // Replay the same setup against the patched LOB, without the exploit's
        // require(balance == 2000), and assert the lender reserve is intact.
        Cash token = new Cash();
        LOB lob = new LOB(token, false);
        Lender lender = new Lender(token);
        BalanceProbe trader = new BalanceProbe();
        trader.setLob(lob);
        token.mint(address(lob), N);
        token.mint(address(lender), N);
        lob.credit(address(trader), N);

        trader.withdraw(N);
        if (trader.seen() > 0) {
            lender.lend(address(trader), trader.seen());
        }

        assertEq(trader.seen(), 0, "callback sees the post-debit balance");
        assertEq(token.balanceOf(address(trader)), N, "trader holds only the withdrawal");
        assertEq(token.balanceOf(address(lender)), N, "lender reserve intact");
        assertEq(lob.traderBalance(address(trader)), 0, "balance cleared");
        console2.log("callback seen", trader.seen());
        console2.log("trader", token.balanceOf(address(trader)));
        console2.log("lender", token.balanceOf(address(lender)));
    }

    /// An honest withdraw still pays the trader and clears the stored balance.
    function test_patched_honestWithdrawStillPays() public {
        Cash token = new Cash();
        LOB lob = new LOB(token, false);
        HonestTrader trader = new HonestTrader();
        token.mint(address(lob), N);
        lob.credit(address(trader), N);

        assertEq(lob.getTraderBalance(address(trader)), N, "credited");
        trader.withdraw(lob, N);

        assertEq(token.balanceOf(address(trader)), N, "paid");
        assertEq(token.balanceOf(address(lob)), 0, "lob emptied");
        assertEq(lob.getTraderBalance(address(trader)), 0, "cleared");
        assertEq(lob.traderBalance(address(trader)), 0, "stored");
    }
}

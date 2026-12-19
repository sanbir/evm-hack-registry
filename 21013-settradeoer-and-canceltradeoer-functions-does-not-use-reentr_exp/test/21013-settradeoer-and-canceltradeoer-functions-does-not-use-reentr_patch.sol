// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): setTradeOer takes a
// nonReentrant lock and writes orders[id].open = false before the gold transfer
// and the ETH refund. Everything else is the vulnerable file, including Exploit.
import {Attacker, Exploit, Gold, TradingPost} from "../patch/src/test/21013-settradeoer-and-canceltradeoer-functions-does-not-use-reentr.sol";

// Patch verification for AuditVault 21013 (setTradeOer has no reentrancy guard).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/21013-settradeoer-and-canceltradeoer-functions-does-not-use-reentr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding21013PatchTest is Test {
    /// Same attack, patched TradingPost: the reentered setTradeOer is refused, so the
    /// seller is paid once and run()'s require(balance == 5 ether) reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("eth drained"));
        e.run{value: 5 ether}();
        assertEq(address(e.attacker()).balance, 0, "no ETH taken");
        assertEq(e.gold().balanceOf(address(e.attacker())), 0, "no gold taken");
        assertEq(address(e.post()).balance, 0, "post unfunded after rollback");

        // Same seller contract and the same reentrancy, without the exploit's final requires.
        Gold gold = new Gold();
        TradingPost post = new TradingPost(gold);
        Attacker attacker = new Attacker(post);
        post.seed(1, address(attacker), 1 ether);
        post.fundGold(500);
        post.fund{value: 5 ether}();
        attacker.go(1);
        assertEq(address(attacker).balance, 1 ether, "only the 1 ETH order");
        assertEq(gold.balanceOf(address(attacker)), 100, "one bonus");
        assertEq(address(post).balance, 4 ether, "other escrow stays");
        (,, bool open) = post.orders(1);
        assertFalse(open, "order closed");

        GuardProbe probe = new GuardProbe(post);
        post.seed(2, address(probe), 1 ether);
        probe.go(2);
        assertTrue(probe.failed(), "reentry refused");
        assertEq(probe.reason(), "ReentrancyGuard: reentrant call", "refused by the guard");
        assertEq(address(probe).balance, 1 ether, "probe paid once");
        assertEq(address(post).balance, 3 ether, "second refund is a single 1 ETH");
        assertEq(gold.balanceOf(address(probe)), 100, "one bonus for the probe");
    }

    /// An honest seller is refunded once, a second call reverts, and a new price is still recorded.
    function test_patched_refundPaysOnceAndPriceUpdateStillWorks() public {
        Gold gold = new Gold();
        TradingPost post = new TradingPost(gold);
        address seller = makeAddr("seller");
        vm.deal(seller, 3 ether);
        post.seed(1, seller, 1 ether);
        post.seed(2, seller, 1 ether);
        post.fundGold(500);
        post.fund{value: 5 ether}();

        vm.prank(seller);
        post.setTradeOer(1);
        assertEq(seller.balance, 4 ether, "1 ETH refund");
        assertEq(gold.balanceOf(seller), 100, "one bonus");
        assertEq(address(post).balance, 4 ether, "other escrow stays");
        (address who, uint256 price1, bool open1) = post.orders(1);
        assertEq(who, seller, "seller unchanged");
        assertEq(price1, 1 ether, "price unchanged when no value is sent");
        assertFalse(open1, "order closed");

        vm.prank(seller);
        vm.expectRevert(bytes("order"));
        post.setTradeOer(1);
        assertEq(seller.balance, 4 ether, "second call pays nothing");
        assertEq(gold.balanceOf(seller), 100, "no second bonus");

        vm.prank(seller);
        post.setTradeOer{value: 2 ether}(2);
        assertEq(seller.balance, 3 ether, "old 1 ETH refunded against a 2 ETH deposit");
        (, uint256 price2, bool open2) = post.orders(2);
        assertEq(price2, 2 ether, "new price recorded");
        assertFalse(open2, "updated order is closed");
        assertEq(gold.balanceOf(seller), 200, "bonus on the second order");
        assertEq(address(post).balance, 5 ether, "new deposit stays after one refund");
        assertEq(gold.balanceOf(address(post)), 300, "two bonuses paid from 500");
    }
}

contract GuardProbe {
    TradingPost public post;
    bool public failed;
    string public reason;

    constructor(TradingPost post_) {
        post = post_;
    }

    function go(uint256 id) external {
        post.setTradeOer(id);
    }

    receive() external payable {
        try post.setTradeOer(1) {}
        catch Error(string memory r) {
            failed = true;
            reason = r;
        }
    }
}

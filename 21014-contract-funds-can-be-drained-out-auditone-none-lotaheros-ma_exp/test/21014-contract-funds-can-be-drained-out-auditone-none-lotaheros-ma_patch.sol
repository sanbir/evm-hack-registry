// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): cancelTradeOer closes
// the order before the refund and holds a nonReentrant lock, as AuditOne
// recommended. Everything else is the vulnerable file, including Exploit.
import "../patch/src/test/21014-contract-funds-can-be-drained-out-auditone-none-lotaheros-ma.sol";

// Patch verification for finding 21014 (cancelTradeOer pays the same order until
// the post is empty). The control (the drain succeeds on the original code) is
// the PoC's own test, test/21014-contract-funds-can-be-drained-out-auditone-none-lotaheros-ma_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding21014PatchTest is Test {
    /// Same attack, patched post: run() reverts on its 6 ETH check. The seller
    /// and the post finish where they started.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        TradingPost post = e.post();
        Attacker attacker = e.attacker();
        assertEq(address(post).balance, 0, "post starts empty");
        assertEq(address(attacker).balance, 0, "seller starts empty");

        vm.expectRevert(bytes("drained"));
        e.run{value: 6 ether}();

        assertEq(address(post).balance, 0, "post not emptied");
        assertEq(address(attacker).balance, 0, "seller gained nothing");
        console2.log("patched run reverted; post", address(post).balance);
        console2.log("seller", address(attacker).balance);

        // The same deployed post and seller: one cancel pays 1 ETH and leaves 5.
        post.seed(7, address(attacker), 1 ether);
        post.fund{value: 6 ether}();
        attacker.go(7);
        assertEq(address(attacker).balance, 1 ether, "paid once");
        assertEq(address(post).balance, 5 ether, "other escrow stays");
        (,, bool open) = post.orders(7);
        assertFalse(open, "order closed");
        console2.log("after one cancel, seller", address(attacker).balance);
        console2.log("post", address(post).balance);
    }

    /// An honest seller is refunded the order price, the order stays closed, and
    /// the lock is free for a later cancel.
    function test_patched_cancelRefundsTheOrderOnce() public {
        TradingPost post = new TradingPost();
        address seller = address(0xBEEF);
        post.seed(7, seller, 1 ether);
        post.seed(8, seller, 1 ether);
        post.fund{value: 6 ether}();

        vm.prank(seller);
        post.cancelTradeOer(7);
        assertEq(seller.balance, 1 ether, "order 7 paid once");
        assertEq(address(post).balance, 5 ether, "5 ETH remains");
        (address seller7, uint256 price7, bool open7) = post.orders(7);
        assertEq(seller7, seller, "seller");
        assertEq(price7, 1 ether, "price");
        assertFalse(open7, "order 7 closed");

        vm.prank(seller);
        vm.expectRevert(bytes("order"));
        post.cancelTradeOer(7);

        vm.prank(seller);
        post.cancelTradeOer(8);
        assertEq(seller.balance, 2 ether, "order 8 paid once");
        assertEq(address(post).balance, 4 ether, "4 ETH remains");
        (,, bool open8) = post.orders(8);
        assertFalse(open8, "order 8 closed");

        // The re-entered cancel reverts inside the lock; the outer refund still pays once.
        TradingPost post2 = new TradingPost();
        ReenterProbe probe = new ReenterProbe(post2, 7);
        post2.seed(7, address(probe), 1 ether);
        post2.fund{value: 6 ether}();
        probe.go();
        assertEq(address(probe).balance, 1 ether, "probe paid once");
        assertEq(address(post2).balance, 5 ether, "probe left 5 ETH");
        assertEq(probe.caught(), abi.encodeWithSignature("Error(string)", "reentrant"), "reentry reverted reentrant");
        console2.log("honest seller", seller.balance);
        console2.log("post left", address(post).balance);
        console2.log("reentering seller", address(probe).balance);
        console2.log("post kept", address(post2).balance);
    }
}

contract ReenterProbe {
    TradingPost internal immutable post;
    uint256 internal immutable id_;
    bytes public caught;

    constructor(TradingPost post_, uint256 id) {
        post = post_;
        id_ = id;
    }

    function go() external {
        post.cancelTradeOer(id_);
    }

    receive() external payable {
        try post.cancelTradeOer(id_) {} catch (bytes memory err) {
            caught = err;
        }
    }
}

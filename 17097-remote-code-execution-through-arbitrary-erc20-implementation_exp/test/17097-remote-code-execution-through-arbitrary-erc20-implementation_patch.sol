// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Marketplace.paySeller books the
// buyer refund and the seller payout in `owed` instead of calling the offer currency, once,
// and only while the offer is not already finalized. Payees pull them with withdraw(currency).
// Everything else is byte-for-byte the vulnerable file, including the MaliciousERC20, the
// Seller and the Exploit.
import "../patch/src/test/17097-remote-code-execution-through-arbitrary-erc20-implementation.sol";

contract HonestToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amt) external {
        balanceOf[to] += amt;
    }

    function transfer(address to, uint256 amt) external returns (bool) {
        require(balanceOf[msg.sender] >= amt, "bal");
        balanceOf[msg.sender] -= amt;
        balanceOf[to] += amt;
        return true;
    }

    function transferFrom(address from, address to, uint256 amt) external returns (bool) {
        require(balanceOf[from] >= amt, "bal");
        balanceOf[from] -= amt;
        balanceOf[to] += amt;
        return true;
    }
}

// Patch verification for finding 17097 (Origin: a malicious ERC20 currency bricks an accepted offer).
// The control (finalize is bricked on the original code) is the PoC's own test,
// test/17097-remote-code-execution-through-arbitrary-erc20-implementation_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding17097PatchTest is Test {
    uint256 internal constant VALUE = 1000 ether;

    /// Same attack, patched Marketplace: finalize no longer calls the malicious token, so the
    /// accepted offer closes and the exploit's own check that it stayed stuck reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Marketplace market = e.marketplace();
        Seller seller = e.seller();
        MaliciousERC20 token = e.token();

        vm.expectRevert(bytes("offer finalized"));
        e.run();

        // The same steps with the exploit's own contracts: Bob offers the malicious token,
        // Alice (the Seller contract) accepts and finalizes.
        uint256 id = seller.create(market);
        market.makeOffer(id, address(token), VALUE);
        seller.accept(market, id, 0);
        assertEq(market.offerStatus(id, 0), 2, "accepted");

        bool finalized = seller.tryFinalize(market, id, 0);
        assertTrue(finalized, "finalize succeeds despite the reverting token");
        assertEq(market.offerStatus(id, 0), 3, "offer closed, not stuck at accepted");
        // The payout is booked; only withdrawing that worthless token would hit its revert.
        assertEq(market.owed(address(token), address(seller)), VALUE, "seller payout booked");
        assertEq(market.owed(address(token), address(this)), 0, "no refund booked");
    }

    /// Honest ERC20 offer: one finalize books 1000, a second finalize reverts, and the seller withdraws exactly 1000.
    function test_patched_honestTokenOfferFinalizesAndPays() public {
        Marketplace market = new Marketplace();
        HonestToken token = new HonestToken();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        token.mint(bob, VALUE);

        vm.prank(alice);
        uint256 id = market.createListing();
        vm.prank(bob);
        market.makeOffer(id, address(token), VALUE);
        assertEq(token.balanceOf(address(market)), VALUE, "escrowed");

        vm.prank(alice);
        market.acceptOffer(id, 0);
        market.finalize(id, 0);
        assertEq(market.offerStatus(id, 0), 3, "finalized");
        assertEq(market.owed(address(token), alice), VALUE, "booked for seller");

        vm.expectRevert(bytes("already finalized"));
        market.finalize(id, 0);
        assertEq(market.offerStatus(id, 0), 3, "stays finalized");
        assertEq(market.owed(address(token), alice), VALUE, "credited once");

        vm.prank(alice);
        market.withdraw(address(token));
        assertEq(token.balanceOf(alice), VALUE, "seller paid");
        assertEq(token.balanceOf(address(market)), 0, "escrow emptied");
        assertEq(market.owed(address(token), alice), 0, "nothing left owed");

        // A second withdraw pays nothing more.
        vm.prank(alice);
        market.withdraw(address(token));
        assertEq(token.balanceOf(alice), VALUE, "no double payout");
    }

    /// ETH offer: one finalize books 5 ETH, a second finalize reverts, and the seller withdraws exactly 5 ETH.
    function test_patched_ethOfferFinalizesAndPays() public {
        Marketplace market = new Marketplace();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        vm.deal(bob, 5 ether);

        vm.prank(alice);
        uint256 id = market.createListing();
        vm.prank(bob);
        market.makeOffer{value: 5 ether}(id, address(0), 5 ether);
        vm.prank(alice);
        market.acceptOffer(id, 0);
        market.finalize(id, 0);
        assertEq(market.offerStatus(id, 0), 3, "finalized");
        assertEq(market.owed(address(0), alice), 5 ether, "booked for seller");

        vm.expectRevert(bytes("already finalized"));
        market.finalize(id, 0);
        assertEq(market.offerStatus(id, 0), 3, "stays finalized");
        assertEq(market.owed(address(0), alice), 5 ether, "credited once");

        vm.prank(alice);
        market.withdraw(address(0));
        assertEq(alice.balance, 5 ether, "seller paid in ETH");
        assertEq(address(market).balance, 0, "escrow emptied");
    }
}

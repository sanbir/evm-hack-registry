// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for FlippazOne (July 2022): unprotected ownerWithdraw* functions.
//
// The fix (patch/fix.diff): the contract's existing `onlyOwner` modifier is added to
// ownerWithdraw, ownerWithdrawTo, ownerWithdrawAll and ownerWithdrawAllTo. The patched
// runtime in patch/runtime/<address>.hex is the patched source (patch/src/FlippazOne.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2022-07-FlippazOne_exp --match-path test/FlippazOne_patch.sol -vv

interface IFlippazOne {
    function owner() external view returns (address);
    function bid() external payable;
    function bids(address) external view returns (uint256);
    function highestBid() external view returns (uint256);
    function highestBidder() external view returns (address);
    function auctionEndTimestamp() external view returns (uint256);
    function ownerWithdraw() external;
    function ownerWithdrawTo(address toAddress) external;
    function ownerWithdrawAll() external;
    function ownerWithdrawAllTo(address toAddress) external;
    function bidderWithdraw() external;
}

contract FlippazOnePatchTest is Test {
    IFlippazOne constant FLIPPAZ = IFlippazOne(0xE85A08Cf316F695eBE7c13736C8Cc38a7Cc3e944);
    // Foundry's DefaultSender: the msg.sender that bids in test/FlippazOne_exp.sol.
    address constant ATTACKER = 0x1804c8AB1F12E6bbf3894d4083f33e07309d1f38;
    // The deployer, which the Ownable constructor made owner (Etherscan contract creator).
    address constant DEPLOYER = 0x7F377Ee93B2C7856838c9Fb7eFFE0bA34399d9D3;
    uint256 constant OWNER_SLOT = 7; // Ownable._owner (after ERC721's 6 slots + Counters)
    uint256 constant FORK_BLOCK = 15_083_765;
    uint256 constant VICTIM_ETH = 1.15 ether; // honest bids already in the contract
    string constant PATCHED_RUNTIME = "patch/runtime/0xe85a08cf316f695ebe7c13736c8cc38a7cc3e944.hex";
    string constant NOT_OWNER = "Ownable: caller is not the owner";

    address alice;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        alice = vm.addr(1);
        vm.label(address(FLIPPAZ), "FlippazOne");
        vm.label(ATTACKER, "attacker");
        vm.label(alice, "alice");
    }

    function _applyPatch() internal {
        vm.etch(address(FLIPPAZ), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The offline fork state holds only the slots the original PoC touched, so `_owner`
    /// reads as zero there. Functionality tests restore the real owner (the deployer).
    function _setRealOwner() internal {
        vm.store(address(FLIPPAZ), bytes32(OWNER_SLOT), bytes32(uint256(uint160(DEPLOYER))));
        assertEq(FLIPPAZ.owner(), DEPLOYER);
    }

    /// Step 1 of the PoC: the attacker bids 2 ETH into the live auction.
    function _attackerBids() internal {
        vm.deal(ATTACKER, 2 ether);
        vm.prank(ATTACKER);
        FLIPPAZ.bid{value: 2 ether}();
    }

    /// Control: on the original code anyone sweeps the whole balance to an address of their choice.
    function test_vulnerable_contractDrained() public {
        assertEq(address(FLIPPAZ).balance, VICTIM_ETH);
        _attackerBids();
        vm.prank(ATTACKER);
        FLIPPAZ.ownerWithdrawAllTo(alice);
        emit log_named_decimal_uint("vulnerable: alice received (ETH)", alice.balance, 18);
        emit log_named_decimal_uint("vulnerable: FlippazOne left (ETH)", address(FLIPPAZ).balance, 18);
        assertEq(address(FLIPPAZ).balance, 0, "auction drained");
        assertEq(alice.balance, VICTIM_ETH + 2 ether, "alice got the honest bids plus the attacker's bid");
    }

    /// Patched: the same two calls; the sweep reverts and every bid stays in escrow.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        _attackerBids();
        assertEq(address(FLIPPAZ).balance, VICTIM_ETH + 2 ether);

        vm.prank(ATTACKER);
        vm.expectRevert(bytes(NOT_OWNER));
        FLIPPAZ.ownerWithdrawAllTo(alice);

        emit log_named_decimal_uint("patched: alice received (ETH)", alice.balance, 18);
        emit log_named_decimal_uint("patched: FlippazOne balance (ETH)", address(FLIPPAZ).balance, 18);
        assertEq(alice.balance, 0, "alice gets nothing");
        assertEq(address(FLIPPAZ).balance, VICTIM_ETH + 2 ether, "auction keeps every bid");
        assertEq(FLIPPAZ.bids(ATTACKER), 2 ether, "attacker's bid is still booked as a bid");
    }

    /// Patched: no ownerWithdraw* variant is callable by a non-owner, even after the auction ends
    /// and with the real owner in place.
    function test_patched_nonOwnerCannotWithdraw() public {
        _applyPatch();
        _setRealOwner();
        _attackerBids();
        vm.warp(FLIPPAZ.auctionEndTimestamp() + 1);
        uint256 before = address(FLIPPAZ).balance;

        vm.startPrank(ATTACKER);
        vm.expectRevert(bytes(NOT_OWNER));
        FLIPPAZ.ownerWithdraw();
        vm.expectRevert(bytes(NOT_OWNER));
        FLIPPAZ.ownerWithdrawTo(ATTACKER);
        vm.expectRevert(bytes(NOT_OWNER));
        FLIPPAZ.ownerWithdrawAll();
        vm.expectRevert(bytes(NOT_OWNER));
        FLIPPAZ.ownerWithdrawAllTo(ATTACKER);
        vm.stopPrank();

        assertEq(address(FLIPPAZ).balance, before, "nothing left the contract");
    }

    /// Patched: the owner can still collect the winning bid after the auction, and sweep the rest.
    function test_patched_ownerCanStillWithdraw() public {
        _applyPatch();
        _setRealOwner();
        _attackerBids(); // highestBid = 2 ETH
        address payee = makeAddr("payee");

        vm.prank(DEPLOYER);
        vm.expectRevert(bytes("Cannot withdraw until auction is ended"));
        FLIPPAZ.ownerWithdrawTo(payee); // the original timing guard is unchanged

        vm.warp(FLIPPAZ.auctionEndTimestamp() + 1);
        vm.prank(DEPLOYER);
        FLIPPAZ.ownerWithdrawTo(payee);
        assertEq(payee.balance, 2 ether, "owner collects highestBid");

        vm.prank(DEPLOYER);
        FLIPPAZ.ownerWithdrawAllTo(payee);
        assertEq(payee.balance, VICTIM_ETH + 2 ether, "owner sweeps the remaining balance");
        assertEq(address(FLIPPAZ).balance, 0);
    }

    /// Patched: bidding and the bidder's own refund path work as before.
    function test_patched_outbidBidderCanWithdraw() public {
        _applyPatch();
        address bidder1 = makeAddr("bidder1");
        address bidder2 = makeAddr("bidder2");
        vm.deal(bidder1, 2 ether);
        vm.deal(bidder2, 3 ether);

        vm.prank(bidder1);
        FLIPPAZ.bid{value: 2 ether}();
        vm.prank(bidder2);
        FLIPPAZ.bid{value: 3 ether}();
        assertEq(FLIPPAZ.highestBidder(), bidder2);
        assertEq(FLIPPAZ.highestBid(), 3 ether);

        vm.prank(bidder1);
        FLIPPAZ.bidderWithdraw();
        assertEq(bidder1.balance, 2 ether, "outbid bidder gets the bid back");
        assertEq(FLIPPAZ.bids(bidder1), 0);
        assertEq(address(FLIPPAZ).balance, VICTIM_ETH + 3 ether);
    }
}

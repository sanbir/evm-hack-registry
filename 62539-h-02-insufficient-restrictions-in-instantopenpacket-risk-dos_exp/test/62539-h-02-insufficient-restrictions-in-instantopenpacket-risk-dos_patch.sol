// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): CardAllocationPool counts the
// VRF requests still waiting for randomness per packetType (`pendingRequests`) and only
// accepts a new instantOpenPacket request while a bundle is free for it. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    CardAllocationPool,
    Packet,
    MockVRFCoordinator,
    InsufficientCardBundles
} from "../patch/src/test/62539-h-02-insufficient-restrictions-in-instantopenpacket-risk-dos.sol";

// Patch verification for finding 62539 (RipIt H-02, instantOpenPacket TOCTOU DoS).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62539-h-02-insufficient-restrictions-in-instantopenpacket-risk-dos_exp.sol.
//
// Run: cd 62539-h-02-insufficient-restrictions-in-instantopenpacket-risk-dos_exp && forge test --offline -vv
contract InstantOpenPacketDosPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant USER1 = 0x00000000000000000000000000000000000A1111;
    address internal constant USER2 = 0x00000000000000000000000000000000000B2222;

    uint256 internal constant PACKET_TYPE = 7;
    uint256 internal constant PACKET_ID_1 = 101;
    uint256 internal constant PACKET_ID_2 = 102;

    MockVRFCoordinator internal coord;
    Packet internal packet;
    CardAllocationPool internal pool;

    function _deploy() internal {
        packet = new Packet();
        coord = new MockVRFCoordinator();
        pool = new CardAllocationPool(address(coord), address(packet));
        coord.setConsumer(address(pool));
        packet.setPool(address(pool));
        packet.setPacketType(PACKET_ID_1, PACKET_TYPE);
        packet.setPacketType(PACKET_ID_2, PACKET_TYPE);
    }

    function _addBundle(uint256 firstCard) internal {
        uint256[] memory cardIds = new uint256[](3);
        cardIds[0] = firstCard;
        cardIds[1] = firstCard + 1;
        cardIds[2] = firstCard + 2;
        pool.addCardBundle(PACKET_TYPE, cardIds);
    }

    function _fulfill(uint256 index, uint256 word) internal {
        uint256[] memory words = new uint256[](1);
        words[0] = word;
        coord.fulfill(coord.requestIds(index), words);
    }

    /// Same attack, patched pool: user2's same-block request is refused up front because
    /// user1's pending request already holds the only bundle. Exploit.run() calls
    /// initiateBurn without a try/catch, so the whole attack reverts with
    /// InsufficientCardBundles and no VRF request is ever left unfulfillable.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(InsufficientCardBundles.selector);
        e.run();

        // Nothing of the attack survived: no stuck request, no locked-packet marker.
        assertEq(e.poolAddr(), address(0), "attack rolled back");
        assertFalse(e.req2Reverted(), "no fulfillment ever reverted");
        assertEq(e.sinkMarkerBalance(), 0, "no locked packet recorded");

        // The same two requests, step by step against the patched pool, to show the
        // state user2 is left in: no pending VRF request, so nothing can get stuck.
        _deploy();
        _addBundle(1);
        packet.initiateBurn(PACKET_ID_1, USER1);
        assertEq(pool.pendingRequests(PACKET_TYPE), 1, "user1's request holds the only bundle");

        vm.expectRevert(InsufficientCardBundles.selector);
        packet.initiateBurn(PACKET_ID_2, USER2);
        assertEq(coord.requestIdCount(), 1, "no VRF request was made for user2");
        (,, address owner2,) = pool.requestIdToPacketOpen(2);
        assertEq(owner2, address(0), "user2 has no request waiting on VRF");

        // user1's fulfillment still pops the bundle and serves user1.
        _fulfill(0, 42);
        assertEq(pool.cardsDelivered(USER1), 3, "user1 served");
        assertEq(pool.fulfilledCount(), 1, "the only request was fulfilled");
        assertEq(pool.pendingRequests(PACKET_TYPE), 0, "reservation released");
        assertEq(pool.bundleCount(PACKET_TYPE), 0, "bundle consumed once");
    }

    /// Honest use: with two bundles, two same-block requests are both accepted and both
    /// VRF fulfillments deliver a bundle; the pending counter returns to zero.
    function test_patched_concurrentRequestsServedWhenBundlesSuffice() public {
        _deploy();
        _addBundle(1);
        _addBundle(4);

        packet.initiateBurn(PACKET_ID_1, USER1);
        packet.initiateBurn(PACKET_ID_2, USER2);
        assertEq(pool.pendingRequests(PACKET_TYPE), 2, "both requests reserved a bundle");
        assertEq(coord.requestIdCount(), 2, "two VRF requests");

        _fulfill(0, 42);
        _fulfill(1, 99);

        assertEq(pool.cardsDelivered(USER1), 3, "user1 served");
        assertEq(pool.cardsDelivered(USER2), 3, "user2 served");
        assertEq(pool.fulfilledCount(), 2, "both fulfilled");
        assertEq(pool.pendingRequests(PACKET_TYPE), 0, "no reservation left");
        assertEq(pool.bundleCount(PACKET_TYPE), 0, "both bundles used");
    }

    /// A refused request is not lost: once the pool is restocked, user2 can open the
    /// same packet and is served.
    function test_patched_refusedRequestSucceedsAfterRestock() public {
        _deploy();
        _addBundle(1);

        packet.initiateBurn(PACKET_ID_1, USER1);
        vm.expectRevert(InsufficientCardBundles.selector);
        packet.initiateBurn(PACKET_ID_2, USER2);
        _fulfill(0, 42);

        _addBundle(10);
        packet.initiateBurn(PACKET_ID_2, USER2);
        _fulfill(1, 99);

        assertEq(pool.cardsDelivered(USER1), 3, "user1 served");
        assertEq(pool.cardsDelivered(USER2), 3, "user2 served after restock");
        assertEq(pool.pendingRequests(PACKET_TYPE), 0, "no reservation left");
    }
}

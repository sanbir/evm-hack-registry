// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Pool.authorizedOpenPacket and
// Pool.instantOpenPacket call packet.finalizeOpen before they pay CARD and before
// card.safeTransferFrom calls the receiver (checks-effects-interactions). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {Exploit, CardValue, Card, Packet, Pool, Manager, Honest} from
    "../patch/src/test/62592-c-01-reentrancy-attack-in-authorizedopenpacket-allows-duplic.sol";

// Patch verification for finding 62592 (reentrancy in authorizedOpenPacket).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62592-c-01-reentrancy-attack-in-authorizedopenpacket-allows-duplic_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62592PatchTest is Test {
    /// Same attack, patched Pool: when the card transfer calls the owner, the packet is
    /// already finalized (owned by the inventory, burn type NONE), so the callback's
    /// cancelBurn reverts with "owner" and the whole open is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        CardValue token = e.token();
        Card card = e.card();
        Packet packet = e.packet();
        Pool pool = e.pool();
        assertEq(token.balanceOf(address(pool)), 200e18, "setup: pool holds two sets");

        vm.expectRevert(bytes("owner"));
        e.run();

        // No second set and no first set: the attacker got nothing, the pool keeps 200 CARD.
        assertEq(token.balanceOf(address(e)), 0, "no CARD paid");
        assertEq(card.balanceOf(address(e)), 0, "no cards");
        assertEq(token.balanceOf(address(pool)), 200e18, "pool keeps both sets");
        assertEq(packet.finalized(), 0, "nothing finalized");
        assertEq(packet.ownerOf(1), address(e), "packet still with its owner");
    }

    /// An honest receiver (no reentry) opened through the manager is still paid exactly
    /// one set, and the packet ends in the inventory.
    function test_patched_honestOpenPaysOneSet() public {
        (CardValue token, Card card, Packet packet, Pool pool, Manager manager) = _deploy();
        Honest honest = new Honest(packet, manager, pool);
        packet.mint(address(honest), 7);

        honest.open(7);

        assertEq(card.balanceOf(address(honest)), 1, "one card");
        assertEq(token.balanceOf(address(honest)), 100e18, "paid once");
        assertEq(packet.finalized(), 1, "one finalize");
        assertEq(packet.ownerOf(7), address(0xBEEF), "packet in inventory");
        assertEq(packet.burnType(7), 0, "burn cleared");
        assertEq(token.balanceOf(address(pool)), 100e18, "second set remains");
    }

    /// The instant-open path still works for an honest owner: one card, one set,
    /// one finalize.
    function test_patched_instantOpenPaysOneSet() public {
        (CardValue token, Card card, Packet packet, Pool pool,) = _deploy();
        packet.mint(address(this), 9);

        packet.initiateBurn(9, packet.INSTANT());

        assertEq(card.balanceOf(address(this)), 1, "one card");
        assertEq(token.balanceOf(address(this)), 100e18, "paid once");
        assertEq(packet.finalized(), 1, "one finalize");
        assertEq(packet.ownerOf(9), address(0xBEEF), "packet in inventory");
        assertEq(token.balanceOf(address(pool)), 100e18, "second set remains");
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onERC721Received.selector;
    }

    function _deploy()
        internal
        returns (CardValue token, Card card, Packet packet, Pool pool, Manager manager)
    {
        token = new CardValue();
        card = new Card();
        packet = new Packet();
        pool = new Pool(card, packet, token);
        manager = new Manager();
        packet.setPool(address(pool));
        packet.setInventory(address(0xBEEF));
        token.mint(address(pool), 200e18);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ProviderRegistry._registerAndStake
// reverts "key taken" when a 48-byte BLS key is already mapped to a provider. Everything else,
// including the Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/46245-blockbuilderblskeytoaddress-can-be-overwritten-in-providerre.sol";

// Patch verification for AuditVault finding 46245 (Primev, Cantina): blockBuilderBLSKeyToAddress
// can be overwritten by a second registerAndStake. The control (the attack succeeds on the
// original code) is the PoC's own test,
// test/46245-blockbuilderblskeytoaddress-can-be-overwritten-in-providerre_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46245PatchTest is Test {
    uint256 constant STAKE = 0.1 ether;
    uint256 constant BID = 10 ether;

    function _key() internal pure returns (bytes[] memory keys) {
        keys = new bytes[](1);
        keys[0] = abi.encodePacked(bytes32(uint256(0x1111)), bytes16(uint128(0x2222)));
    }

    /// Same attack, patched registry: the second registration of the honest provider's key
    /// reverts, so the whole run() is rolled back and the key still names the honest provider.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.deal(address(this), 1 ether);

        vm.expectRevert(bytes("key taken"));
        e.run{value: 0.2 ether}();

        // No harm: the attacker holds no bid, no winner was recorded for it, the key is unclaimed
        // by the attacker, and the attacker is not registered.
        assertEq(e.token().balanceOf(address(e)), 0, "attacker got no bid");
        assertEq(e.tracker().winnerOf(1), address(0), "no winner recorded for the attacker");
        assertEq(e.registry().getEoaFromBLSKey(_key()[0]), address(0), "key not mapped to the attacker");
        assertFalse(e.registry().providerRegistered(address(e)), "attacker not registered");
        assertFalse(e.honestBlocked(), "honest open never blocked");
        assertEq(address(this).balance, 1 ether, "0.2 ether returned to the caller");
    }

    /// The same sequence step by step: the honest provider keeps the key, the oracle records it
    /// as the winner, and its openCommitment collects the 10 ether bid.
    function test_patched_honestWinnerIsPaid() public {
        ERC20 token = new ERC20("BID", 18);
        ProviderRegistry registry = new ProviderRegistry(STAKE);
        BlockTracker tracker = new BlockTracker(registry);
        Commitment commitment = new Commitment(tracker, token);
        Honest honest = new Honest();
        Bidder bidder = new Bidder();
        bytes[] memory keys = _key();

        honest.register{value: STAKE}(registry, keys);
        token.mint(address(bidder), BID);
        bidder.lock(commitment, token, 1, BID);

        // The attacker's copy of the key is rejected.
        address attacker = makeAddr("attacker");
        vm.deal(attacker, STAKE);
        vm.prank(attacker);
        vm.expectRevert(bytes("key taken"));
        registry.registerAndStake{value: STAKE}(keys);

        assertEq(registry.getEoaFromBLSKey(keys[0]), address(honest), "key still names the honest provider");
        tracker.recordL1Block(1, keys[0]);
        assertEq(tracker.winnerOf(1), address(honest), "honest provider is the winner");

        honest.open(commitment, 1);
        assertEq(token.balanceOf(address(honest)), BID, "honest provider paid 10 ether");
        assertEq(commitment.escrow(1), 0, "escrow released");
    }

    /// Registration still works for providers with distinct keys, including several keys at once.
    function test_patched_distinctKeysRegister() public {
        ProviderRegistry registry = new ProviderRegistry(STAKE);
        address p1 = makeAddr("p1");
        address p2 = makeAddr("p2");
        vm.deal(p1, STAKE);
        vm.deal(p2, STAKE);

        bytes[] memory k1 = new bytes[](2);
        k1[0] = abi.encodePacked(bytes32(uint256(1)), bytes16(uint128(1)));
        k1[1] = abi.encodePacked(bytes32(uint256(2)), bytes16(uint128(2)));
        bytes[] memory k2 = new bytes[](1);
        k2[0] = abi.encodePacked(bytes32(uint256(3)), bytes16(uint128(3)));

        vm.prank(p1);
        registry.registerAndStake{value: STAKE}(k1);
        vm.prank(p2);
        registry.registerAndStake{value: STAKE}(k2);

        assertEq(registry.getEoaFromBLSKey(k1[0]), p1, "p1 key 0");
        assertEq(registry.getEoaFromBLSKey(k1[1]), p1, "p1 key 1");
        assertEq(registry.getEoaFromBLSKey(k2[0]), p2, "p2 key");
        assertEq(registry.providerStakes(p1), STAKE, "p1 stake");
        assertEq(registry.providerStakes(p2), STAKE, "p2 stake");
        assertTrue(registry.providerRegistered(p2), "p2 registered");
    }

    receive() external payable {}
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MesonPool.releaseDigest()
// signs the 52-byte message encodedSwap ‖ recipient under "\x19Ethereum Signed
// Message:\n52", the legacy release format Meson shipped after TOB-MES-1. The untyped
// request stays a 32-byte message under "\n32", so the two can no longer share a digest.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import {Exploit, MesonPool, MesonUSDC} from
    "../patch/src/test/18099-hash-collisions-in-untyped-signatures-trailofbits-meson-prot.sol";

// Patch verification for finding 18099 (hash collisions in untyped signatures).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/18099-hash-collisions-in-untyped-signatures-trailofbits-meson-prot_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding18099PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    /// Anvil/Hardhat default account 0: the address the PoC uses as the initiator.
    uint256 internal constant INITIATOR_KEY = 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80;

    /// Same attack, patched pool: the request signature on swap1 no longer recovers the
    /// initiator as a release of swap2, so release() reverts and no USDC moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MesonPool pool = e.pool();
        MesonUSDC usdc = e.token();

        // The collision itself still exists (it is a property of keccak, not of the pool) ...
        assertEq(
            e.SWAP1(), uint256(keccak256(abi.encodePacked(e.SWAP2(), ATTACKER))), "swap1 = keccak256(swap2, attacker)"
        );
        // ... but it no longer makes the two messages share an eth_sign digest.
        assertTrue(
            pool.requestDigest(e.SWAP1()) != pool.releaseDigest(e.SWAP2(), ATTACKER), "request and release digests differ"
        );

        // 1. The exact PoC transaction reverts at the release signature check.
        vm.expectRevert(bytes("Invalid signature"));
        e.run();
        assertEq(usdc.balanceOf(ATTACKER), 0, "attacker got nothing");

        // 2. The same release step against a funded, locked pool: the 1,000 USDC stays.
        pool.fund(e.LOCKED());
        pool.lock(e.SWAP2(), e.INITIATOR());
        assertTrue(pool.checkRequest(e.SWAP1(), e.SIG_V(), e.SIG_R(), e.SIG_S(), e.INITIATOR()), "request sig valid");

        // Read the PoC's constants first: vm.expectRevert applies to the very next call.
        (uint256 swap2, uint8 v, bytes32 r, bytes32 s) = (e.SWAP2(), e.SIG_V(), e.SIG_R(), e.SIG_S());
        vm.expectRevert(bytes("Invalid signature"));
        pool.release(swap2, ATTACKER, v, r, s);

        assertEq(usdc.balanceOf(ATTACKER), 0, "attacker still has nothing");
        assertEq(usdc.balanceOf(address(pool)), 1_000e6, "pool keeps the locked 1000 USDC");
        assertTrue(pool.locked(), "swap2 still locked");
    }

    /// The patched pool still releases a swap when the initiator signs the real release
    /// message: "\x19Ethereum Signed Message:\n52" ‖ encodedSwap ‖ recipient.
    function test_patched_honestReleaseStillPays() public {
        Exploit e = new Exploit();
        MesonPool pool = e.pool();
        MesonUSDC usdc = e.token();
        address initiator = vm.addr(INITIATOR_KEY);
        assertEq(initiator, e.INITIATOR(), "key matches the PoC initiator");
        address recipient = makeAddr("recipient");

        pool.fund(e.LOCKED());
        pool.lock(e.SWAP2(), initiator);

        // What an eth_sign wallet signs for a 52-byte message, built independently.
        bytes32 digest =
            keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n52", e.SWAP2(), recipient));
        assertEq(pool.releaseDigest(e.SWAP2(), recipient), digest, "release digest is the 52-byte eth_sign hash");
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(INITIATOR_KEY, digest);

        // A release signature for one recipient cannot be redirected to another.
        uint256 swap2 = e.SWAP2();
        vm.expectRevert(bytes("Invalid signature"));
        pool.release(swap2, ATTACKER, v, r, s);

        uint256 paid = pool.release(swap2, recipient, v, r, s);
        assertEq(paid, 1_000e6, "net paid");
        assertEq(usdc.balanceOf(recipient), 1_000e6, "recipient received 1000 USDC");
        assertEq(usdc.balanceOf(address(pool)), 0, "pool paid out");
        assertFalse(pool.locked(), "swap released");

        // The untyped request path is unchanged: the initiator's request signature on swap1
        // (a 32-byte "\n32" message) still verifies as a request.
        assertTrue(pool.checkRequest(e.SWAP1(), e.SIG_V(), e.SIG_R(), e.SIG_S(), initiator), "request path unchanged");
    }
}

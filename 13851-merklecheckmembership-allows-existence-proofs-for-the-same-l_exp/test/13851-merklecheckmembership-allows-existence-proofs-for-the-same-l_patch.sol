// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ExitGame.checkMembership requires
// index < 2**(proof.length/32), the check OmiseGo added to Merkle.checkMembership in
// plasma-contracts PR #547. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import {Exploit, Coin, ExitGame} from
    "../patch/src/test/13851-merklecheckmembership-allows-existence-proofs-for-the-same-l.sol";

// Patch verification for finding 13851 (Merkle.checkMembership accepts one leaf at many indices).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/13851-merklecheckmembership-allows-existence-proofs-for-the-same-l_exp.sol.
//
// Run: forge test -vv
contract MerkleIndexBoundPatchTest is Test {
    /// Same attack, patched ExitGame: the proof is rejected at index 65536, so the whole run
    /// (including the first 1 ETH exit) is rolled back and the pool keeps both deposits.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        ExitGame game = exploit.game();
        Coin coin = exploit.coin();
        assertEq(coin.balanceOf(address(game)), 2 ether, "setup: pool holds 2 ETH");

        vm.expectRevert(bytes("Index does not match the length of the proof"));
        exploit.run();

        assertEq(coin.balanceOf(address(game)), 2 ether, "pool keeps both deposits");
        assertEq(coin.balanceOf(address(exploit)), 0, "attacker got nothing");
        assertEq(game.paid(), 0, "nothing paid");
        assertEq(game.overpaid(), 0, "no overpayment");
        bytes32 leaf = game.depositLeaf();
        assertFalse(game.exited(keccak256(abi.encodePacked("deposit", leaf, uint256(65536)))), "65536 not exited");
    }

    /// The bound alone: the high index reverts, the real index still verifies.
    function test_patched_highIndexRejectedRealIndexAccepted() public {
        Coin coin = new Coin();
        ExitGame game = new ExitGame(coin);
        bytes32 leaf = game.depositLeaf();
        bytes memory proof = game.proof();
        bytes32 root = game.root();

        assertTrue(game.checkMembership(leaf, 0, root, proof), "index 0 verifies");
        // 65535 = 2**16 - 1 is the largest index a 16-word proof can address; it is in range
        // (no revert) but walks a different path, so it does not match the root.
        assertFalse(game.checkMembership(leaf, 65535, root, proof), "65535 in range, wrong path");

        vm.expectRevert(bytes("Index does not match the length of the proof"));
        game.checkMembership(leaf, 65536, root, proof);
        vm.expectRevert(bytes("Index does not match the length of the proof"));
        game.checkMembership(leaf, 2 ** 17, root, proof);
    }

    /// An honest deposit exit still works and is paid exactly once.
    function test_patched_depositExitPaysOnce() public {
        Coin coin = new Coin();
        ExitGame game = new ExitGame(coin);
        coin.mint(address(game), 2 ether);
        bytes32 leaf = game.depositLeaf();
        bytes memory proof = game.proof();

        game.processExit(leaf, 0, proof);
        assertEq(coin.balanceOf(address(this)), 1 ether, "depositor received 1 ETH");
        assertEq(game.paid(), 1 ether, "paid 1 ETH");

        vm.expectRevert(bytes("exited"));
        game.processExit(leaf, 0, proof);
        vm.expectRevert(bytes("Index does not match the length of the proof"));
        game.processExit(leaf, 65536, proof);

        assertEq(coin.balanceOf(address(game)), 1 ether, "other deposit stays in the pool");
        assertEq(game.overpaid(), 0, "no overpayment");
    }
}

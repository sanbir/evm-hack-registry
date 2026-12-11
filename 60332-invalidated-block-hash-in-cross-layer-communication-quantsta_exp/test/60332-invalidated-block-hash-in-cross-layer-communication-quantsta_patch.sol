// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ChildCheckpoint.optimismSendBlockInfo
// rejects a zero block hash before it writes the checkpoint, as Quantstamp recommended for
// _processMessageFromRoot (finding 60332). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {
    ChildCheckpoint,
    Exploit,
    Token
} from "../patch/src/test/60332-invalidated-block-hash-in-cross-layer-communication-quantsta.sol";

// Patch verification for finding 60332 (zero block hash invalidates a checkpoint proof).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/60332-invalidated-block-hash-in-cross-layer-communication-quantsta_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding60332PatchTest is Test {
    bytes32 constant REAL_HASH = keccak256("pheasant-block-42");

    /// Same attack, patched child: the zero write reverts, so the whole run is rolled back.
    /// The escrow is untouched and the real hash is never overwritten.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        ChildCheckpoint child = e.child();

        vm.expectRevert(bytes("zero hash"));
        e.run();

        assertEq(e.paid(), 0, "run state rolled back");
        assertEq(token.balanceOf(address(child)), 0, "nothing escrowed after rollback");
        assertEq(token.balanceOf(address(e)), 0, "no bUSD minted after rollback");
        assertEq(child.writes(), 0, "no checkpoint write survived");
        assertEq(child.blockHashs(42), bytes32(0), "no checkpoint survived");
    }

    /// The attack's steps one by one against the patched child: the zero write is rejected,
    /// the real hash stays stored, and the same proof releases the 250 bUSD.
    function test_patched_zeroHashRejectedAndProofPays() public {
        Token token = new Token("Bridge USD", "bUSD", 18);
        ChildCheckpoint child = new ChildCheckpoint(token);
        token.mint(address(this), 250 ether);
        token.approve(address(child), 250 ether);
        child.deposit(250 ether);
        child.optimismSendBlockInfo(42, REAL_HASH);

        address anyone = makeAddr("anyone");
        vm.prank(anyone);
        vm.expectRevert(bytes("zero hash"));
        child.optimismSendBlockInfo(42, bytes32(0));

        assertEq(child.blockHashs(42), REAL_HASH, "real hash kept");
        assertEq(child.writes(), 1, "only the real write counted");

        uint256 paid = child.claim(REAL_HASH);
        assertEq(paid, 250 ether, "proof pays N");
        assertEq(token.balanceOf(address(child)), 0, "escrow released");
        assertEq(token.balanceOf(address(this)), 250 ether, "claimer received N");
    }

    /// Non-zero checkpoints still work as before: a later non-zero hash updates the checkpoint,
    /// a stale proof gets nothing, and the proof for the current hash pays.
    function test_patched_nonZeroCheckpointUpdatesStillWork() public {
        Token token = new Token("Bridge USD", "bUSD", 18);
        ChildCheckpoint child = new ChildCheckpoint(token);
        token.mint(address(this), 100 ether);
        token.approve(address(child), 100 ether);
        child.deposit(100 ether);

        bytes32 first = keccak256("first");
        bytes32 second = keccak256("second");
        child.optimismSendBlockInfo(42, first);
        child.optimismSendBlockInfo(42, second);
        assertEq(child.writes(), 2, "both non-zero writes accepted");
        assertEq(child.blockHashs(42), second, "latest hash stored");

        assertEq(child.claim(first), 0, "stale proof pays nothing");
        assertEq(token.balanceOf(address(child)), 100 ether, "escrow kept for stale proof");
        assertEq(child.claim(second), 100 ether, "current proof pays");
        assertEq(token.balanceOf(address(this)), 100 ether, "claimer received escrow");
    }
}

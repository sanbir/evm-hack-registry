// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Hinkal.transact() requires the
// verified input to consist of the input nullifiers only, the "validate dimensions against
// the circom data" fix Hinkal shipped for this finding. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    USDC,
    Hinkal,
    VictimDepositor
} from "../patch/src/test/60148-the-protocol-can-be-drained-through-commitment-duplication-q.sol";

// Patch verification for finding 60148 (Hinkal commitment duplication).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/60148-the-protocol-can-be-drained-through-commitment-duplication-q_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding60148PatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant BOB = 0x4444444444444444444444444444444444444444;
    uint256 internal constant ALICE_IN = 1_000_001e6;
    uint256 internal constant VICTIM_IN = 1_000_000e6;

    USDC internal token;
    Hinkal internal hinkal;

    /// Same state as Exploit.run(): honest proof for nullifier 7, another depositor's
    /// 1,000,000 USDC (note 11), Alice's 1,000,001 USDC (note 7). Here the test is Alice.
    function _setUpPool() internal {
        token = new USDC();
        hinkal = new Hinkal(token);
        uint256[] memory honest = new uint256[](1);
        honest[0] = 7;
        hinkal.registerProof(honest);

        VictimDepositor victim = new VictimDepositor();
        token.mint(address(victim), VICTIM_IN);
        victim.deposit(token, hinkal, 11, VICTIM_IN);

        token.mint(address(this), ALICE_IN);
        token.approve(address(hinkal), ALICE_IN);
        hinkal.deposit(7, ALICE_IN);
    }

    function _outputs()
        internal
        view
        returns (uint256[] memory newNulls, uint256[] memory newAmounts, address[] memory newOwners)
    {
        newNulls = new uint256[](2);
        newNulls[0] = 8;
        newNulls[1] = 9;
        newAmounts = new uint256[](2);
        newAmounts[0] = 1_000_000e6;
        newAmounts[1] = 1e6;
        newOwners = new address[](2);
        newOwners[0] = address(this);
        newOwners[1] = BOB;
    }

    /// Same attack, patched Hinkal: the transact call with nullifier 7 moved into tokenIds
    /// reverts with "dimensions", so no unbacked note is created and nothing is drained.
    function test_patched_exploitBlocked() public {
        // 1) The PoC's own Exploit, unchanged: run() reverts at the swapped transact.
        Exploit e = new Exploit();
        vm.expectRevert(bytes("dimensions"));
        e.run();
        assertEq(e.withdrawn(), 0, "exploit withdrew nothing");

        // 2) The same steps against a live pool, so the victim's funds can be checked.
        _setUpPool();
        assertEq(token.balanceOf(address(hinkal)), ALICE_IN + VICTIM_IN, "pool funded");

        uint256[] memory tokenIds = new uint256[](1);
        tokenIds[0] = 7;
        uint256[] memory emptyNulls = new uint256[](0);
        (uint256[] memory newNulls, uint256[] memory newAmounts, address[] memory newOwners) = _outputs();

        vm.expectRevert(bytes("dimensions"));
        hinkal.transact(tokenIds, emptyNulls, newNulls, newAmounts, newOwners);

        // No duplicate note exists: note 8 was never created.
        (address owner8, uint256 amount8,) = hinkal.commitments(8);
        assertEq(owner8, address(0), "no new note for Alice");
        assertEq(amount8, 0, "no new note amount");
        vm.expectRevert(bytes("owner"));
        hinkal.withdraw(8, ATTACKER);

        // Alice can only take back her own deposit; the other depositor's 1,000,000 stays.
        hinkal.withdraw(7, ATTACKER);
        assertEq(token.balanceOf(ATTACKER), ALICE_IN, "Alice gets only her 1,000,001");
        assertEq(token.balanceOf(address(hinkal)), VICTIM_IN, "other depositor's 1,000,000 stays");
    }

    /// The honest transfer still works: nullifier 7 in inputNullifiers is accepted and spent,
    /// the two new notes are withdrawable, the old note and the proof cannot be reused.
    function test_patched_honestTransferStillWorks() public {
        _setUpPool();
        uint256[] memory noTokenIds = new uint256[](0);
        uint256[] memory nulls = new uint256[](1);
        nulls[0] = 7;
        (uint256[] memory newNulls, uint256[] memory newAmounts, address[] memory newOwners) = _outputs();

        hinkal.transact(noTokenIds, nulls, newNulls, newAmounts, newOwners);
        assertTrue(hinkal.nullified(7), "old note nullified");

        vm.expectRevert(bytes("null"));
        hinkal.withdraw(7, ATTACKER);
        vm.expectRevert(bytes("used"));
        hinkal.transact(noTokenIds, nulls, newNulls, newAmounts, newOwners);

        hinkal.withdraw(8, ATTACKER);
        vm.prank(BOB);
        hinkal.withdraw(9, BOB);
        assertEq(token.balanceOf(ATTACKER), 1_000_000e6, "Alice withdraws her 1,000,000 note");
        assertEq(token.balanceOf(BOB), 1e6, "Bob withdraws his 1 USDC note");
        assertEq(token.balanceOf(address(hinkal)), VICTIM_IN, "other depositor's 1,000,000 stays");
    }
}

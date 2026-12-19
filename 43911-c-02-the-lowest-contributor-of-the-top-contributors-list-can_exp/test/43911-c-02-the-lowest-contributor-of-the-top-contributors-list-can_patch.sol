// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): when the top-33 list
// is full, Board._update inserts/updates the depositor first and removes the
// lowest contributor only if that insert added a new key, as the live ULTI
// contract does in _updateTopContributors. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/43911-c-02-the-lowest-contributor-of-the-top-contributors-list-can.sol";

// Patch verification for finding 43911 (an existing top contributor kicks the
// lowest seat). The control (the attack succeeds on the original code) is the
// PoC's own test, test/43911-c-02-the-lowest-contributor-of-the-top-contributors-list-can_exp.sol.
//
// Run offline: cd 43911-c-02-the-lowest-contributor-of-the-top-contributors-list-can_exp && forge test --offline -vv
contract Finding43911PatchTest is Test {
    /// Same Exploit, patched Board: the caller's second deposit updates their
    /// existing row and does not evict address 32, so run()'s
    /// require(kicked == VICTIM) reverts and the whole attack is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("lowest was not removed"));
        e.run();

        // Constructor state remains: 3300 ULTI still sit on the board, nobody paid.
        assertEq(e.token().balanceOf(address(e.board())), 3300 ether, "pool intact");
        assertEq(e.token().balanceOf(address(e.sybil())), 0, "sybil unpaid");
        assertEq(e.token().balanceOf(e.VICTIM()), 0, "victim unpaid");
        assertEq(e.board().length(), 0, "run rolled back");
        assertEq(e.board().kicked(), address(0), "nobody kicked");
    }

    /// Honest flow on the patched Board (fixedMode = false, the path Exploit
    /// uses): an existing top contributor can raise their score without
    /// evicting the lowest seat, a 1-score sybil is refused, and pay() still
    /// sends the 100 ULTI seat bonus to the contributor who scored 968.
    function test_patched_existingDepositorKeepsLowestSeat() public {
        ERC20 token = new ERC20();
        Board board = new Board(token, false);
        token.mint(address(board), 3300 ether);
        board.deposit(1_000_000 ether);
        for (uint256 i = 1; i <= 32; i++) {
            board.seed(address(uint160(i)), (1000 - i) * 1 ether);
        }
        assertEq(board.length(), 33, "list full");
        assertEq(board.minContributor(), address(uint160(32)), "min is victim");

        board.deposit(1 ether);
        assertEq(board.length(), 33, "existing update keeps 33");
        assertTrue(board.contains(address(uint160(32))), "victim stays");
        assertEq(board.kicked(), address(0), "nobody kicked");
        assertEq(board.contributionOf(address(this)), 1_000_001 ether, "caller score updated");

        Sybil sybil = new Sybil(board);
        sybil.poke(1 ether);
        assertFalse(board.contains(address(sybil)), "sybil excluded");
        assertTrue(board.contains(address(uint160(32))), "victim still seated");

        board.pay();
        assertEq(token.balanceOf(address(uint160(32))), 100 ether, "victim paid");
        assertEq(token.balanceOf(address(sybil)), 0, "sybil unpaid");
        assertEq(token.balanceOf(address(board)), 0, "pool paid out");
    }

    /// A new depositor whose score beats the minimum still replaces the lowest
    /// seat, so the patched list continues to admit stronger contributors.
    function test_patched_higherNewcomerStillReplacesLowest() public {
        ERC20 token = new ERC20();
        Board board = new Board(token, false);
        board.deposit(1_000_000 ether);
        for (uint256 i = 1; i <= 32; i++) {
            board.seed(address(uint160(i)), (1000 - i) * 1 ether);
        }
        address newcomer = address(uint160(99));
        board.seed(newcomer, 2000 ether);
        assertEq(board.length(), 33, "still 33");
        assertTrue(board.contains(newcomer), "newcomer seated");
        assertFalse(board.contains(address(uint160(32))), "lowest replaced");
        assertEq(board.kicked(), address(uint160(32)), "lowest recorded as kicked");
        assertEq(board.values(newcomer), 2000 ether, "newcomer score stored");
    }
}

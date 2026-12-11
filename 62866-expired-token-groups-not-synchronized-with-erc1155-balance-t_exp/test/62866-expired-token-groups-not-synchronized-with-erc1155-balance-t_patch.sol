// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): EVMAuth1155._pruneGroups now
// calls _burn for the expired amount before emitting ExpiredTokensBurned, the fix EVMAuth
// shipped (evmauth-core PR #39, commit 54a99e3: prune calls _burnPrunedTokens, which burns
// through the ERC1155 _update). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/62866-expired-token-groups-not-synchronized-with-erc1155-balance-t.sol";

// Patch verification for finding 62866 (TOB-RADIUS-2, expired token groups not synchronized
// with ERC1155 balance tracking). The control (the attack succeeds on the original code) is
// the PoC's own test, test/62866-expired-token-groups-not-synchronized-with-erc1155-balance-t_exp.sol.
//
// Run offline: forge test --offline -vv
contract ExpiredGroupDesyncPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ALICE = address(0xA11cE);
    address internal constant BOB = address(0xB0B);
    uint256 internal constant TOKEN_ID = 1;

    /// Same attack, patched contract: prune burns the 100 expired tokens, so the transfer of
    /// 50 "expired" tokens to the sink reverts and no phantom balance reaches it.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        EVMAuth1155 token = e.token();
        MarkerToken marker = e.marker();

        vm.expectRevert(
            abi.encodeWithSelector(ERC1155.ERC1155InsufficientBalance.selector, address(e), 0, 50, TOKEN_ID)
        );
        e.run();

        // The harm does not happen: nothing reached the sink, no phantom balance anywhere.
        assertEq(token.balanceOf(SINK, TOKEN_ID), 0, "sink holds no expired tokens");
        assertEq(token.balanceOf(address(e), TOKEN_ID), 0, "attacker holds no expired tokens");
        assertEq(marker.balanceOf(SINK), 0, "no phantom marker at the sink");
        assertEq(e.phantomTransferred(), 0, "nothing transferred");
    }

    /// The finding's exact scenario on the patched contract: 100 tokens with a 60 s TTL,
    /// warp past expiry, prune. Both ledgers now read 0 and the 50-token transfer reverts.
    function test_patched_pruneBurnsExpiredBalance() public {
        EVMAuth1155 token = new EVMAuth1155();
        token.mintWithExpiry(ALICE, TOKEN_ID, 100, block.timestamp + 60);

        vm.warp(block.timestamp + 61);
        vm.expectEmit(true, true, true, true, address(token));
        emit ERC1155.TransferSingle(address(this), ALICE, address(0), TOKEN_ID, 100);
        token.prune(ALICE, TOKEN_ID);

        assertEq(token.groupBalanceOf(ALICE, TOKEN_ID), 0, "group ledger pruned");
        assertEq(token.balanceOf(ALICE, TOKEN_ID), 0, "ERC1155 balance burned in sync");

        vm.prank(ALICE);
        vm.expectRevert(abi.encodeWithSelector(ERC1155.ERC1155InsufficientBalance.selector, ALICE, 0, 50, TOKEN_ID));
        token.safeTransferFrom(ALICE, BOB, TOKEN_ID, 50, "");
        assertEq(token.balanceOf(BOB, TOKEN_ID), 0, "Bob receives nothing");
    }

    /// Honest users are unaffected: pruning burns only the expired group, and the tokens that
    /// are still valid stay in the ERC1155 balance and can be transferred.
    function test_patched_validTokensStillTransferable() public {
        EVMAuth1155 token = new EVMAuth1155();
        token.mintWithExpiry(ALICE, TOKEN_ID, 100, block.timestamp + 60); // expires first
        token.mintWithExpiry(ALICE, TOKEN_ID, 40, block.timestamp + 3600); // still valid later

        // Before any expiry a prune changes nothing.
        token.prune(ALICE, TOKEN_ID);
        assertEq(token.balanceOf(ALICE, TOKEN_ID), 140, "nothing burned before expiry");
        assertEq(token.groupBalanceOf(ALICE, TOKEN_ID), 140, "groups intact before expiry");

        // After the first group expires, only its 100 tokens are burned.
        vm.warp(block.timestamp + 61);
        token.prune(ALICE, TOKEN_ID);
        assertEq(token.balanceOf(ALICE, TOKEN_ID), 40, "only the expired 100 burned");
        assertEq(token.groupBalanceOf(ALICE, TOKEN_ID), 40, "ledgers agree");

        // The 40 valid tokens move normally; one more than that does not.
        vm.prank(ALICE);
        token.safeTransferFrom(ALICE, BOB, TOKEN_ID, 40, "");
        assertEq(token.balanceOf(BOB, TOKEN_ID), 40, "Bob receives the valid tokens");
        assertEq(token.balanceOf(ALICE, TOKEN_ID), 0, "Alice spent her valid tokens");

        vm.prank(BOB);
        vm.expectRevert(abi.encodeWithSelector(ERC1155.ERC1155InsufficientBalance.selector, BOB, 40, 41, TOKEN_ID));
        token.safeTransferFrom(BOB, ALICE, TOKEN_ID, 41, "");
    }
}

// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// Patched SofamonMinter: commitToMint's signer digest includes msg.sender.
// The Exploit and its precomputed sender-less signature are unchanged.
import "../patch/src/test/41365-h-01-signatures-can-be-replayed-using-different-addresses-pa.sol";

// Patch verification for finding 41365 (H-01). The control — the same signature
// replay succeeding on the original code — is the PoC's own test. Both files
// define SofamonMinter, so they stay in separate compilation units.
//
// Run offline from this folder: forge test --offline -vv
contract Finding41365PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant SIGNER = 0x7E5F4552091A69125d5DfCb7b8C2659029395Bdf;
    uint256 internal constant SIGNER_PK = 1;

    function _sign(
        uint256 collectionId,
        uint256 spins,
        uint256 nonce,
        uint256 value,
        address recipient,
        address executor
    ) internal pure returns (bytes memory) {
        bytes32 inner = keccak256(abi.encodePacked(collectionId, spins, nonce, value, recipient, executor));
        bytes32 digest = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", inner));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SIGNER_PK, digest);
        return abi.encodePacked(r, s, v);
    }

    /// Same attack, patched minter: the precomputed signature omits msg.sender,
    /// so the first commitToMint reverts and no ticket or harm marker is written.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MarkerToken marker = e.marker();
        SofamonMinter vuln = e.vuln();

        assertEq(marker.balanceOf(SINK), 0, "sink starts empty");
        assertEq(marker.totalSupply(), 0, "no spins marked yet");
        assertEq(e.ticketCount(), 0, "no tickets recorded yet");
        assertEq(e.unauthorizedSpins(), 0, "no unauthorized spins yet");
        assertEq(vuln.userNonce(address(this)), 0, "nonce book starts at 0");

        vm.expectRevert(SofamonMinter.NotApproved.selector);
        e.run();

        assertEq(e.ticketCount(), 0, "no ticket recorded");
        assertEq(e.grantedSpins(), 0, "no spins granted");
        assertEq(e.unauthorizedSpins(), 0, "no unauthorized spins");
        assertEq(e.distinctSendersPassed(), 0, "no sender passed the signer check");
        assertEq(e.sinkHarm(), 0, "harm not recorded");
        assertEq(marker.balanceOf(SINK), 0, "sink still empty");
        assertEq(marker.totalSupply(), 0, "marker was not minted");
        assertEq(vuln.userNonce(address(this)), 0, "reverted commit did not bump a nonce");
    }

    /// A signature that includes the caller still commits once: one ticket of 5
    /// spins, nonce 1. The same bytes fail from a second nonce-0 account and
    /// fail again for the original caller once that nonce is spent. A later
    /// paid commit for nonce 1 forwards the fee and writes a second ticket.
    function test_patched_boundSignatureCommitsOnce() public {
        assertEq(vm.addr(SIGNER_PK), SIGNER, "signer key");
        (SofamonMinter minter, address feeTo) = _freshMinter();
        address caller = makeAddr("caller");
        address recipient = makeAddr("recipient");
        uint256 ticket = _commit(minter, caller, recipient, 0, 0);
        _assertTicket(minter, ticket, recipient);
        assertEq(minter.userNonce(caller), 1, "caller nonce consumed");
        assertEq(feeTo.balance, 0, "zero-value commit sends no fee");

        address other = makeAddr("other");
        bytes memory sig = _sign(1, 5, 0, 0, recipient, caller);
        vm.prank(other);
        vm.expectRevert(SofamonMinter.NotApproved.selector);
        minter.commitToMint(1, 5, recipient, sig);
        assertEq(minter.userNonce(other), 0, "other caller stays at nonce 0");
        _assertTicket(minter, ticket, recipient);

        vm.prank(caller);
        vm.expectRevert(SofamonMinter.NotApproved.selector);
        minter.commitToMint(1, 5, recipient, sig);
        assertEq(minter.userNonce(caller), 1, "stale signature did not consume nonce 1");

        _paidSecondCommit(minter, feeTo, caller, recipient, ticket);
    }

    function _freshMinter() internal returns (SofamonMinter minter, address feeTo) {
        feeTo = makeAddr("feeTo");
        minter = new SofamonMinter(makeAddr("controller"), SIGNER, feeTo, IRng(address(new Rng())));
    }

    function _commit(SofamonMinter minter, address caller, address recipient, uint256 nonce, uint256 value)
        internal
        returns (uint256 ticket)
    {
        bytes memory sig = _sign(1, 5, nonce, value, recipient, caller);
        if (value != 0) vm.deal(caller, value);
        vm.prank(caller);
        if (value != 0) ticket = minter.commitToMint{value: value}(1, 5, recipient, sig);
        else ticket = minter.commitToMint(1, 5, recipient, sig);
    }

    function _assertTicket(SofamonMinter minter, uint256 ticket, address recipient) internal view {
        (address owner, uint128 collectionId, uint128 spins) = minter.dataOf(ticket);
        assertEq(owner, recipient, "ticket credits the signed minter");
        assertEq(collectionId, 1, "collection");
        assertEq(spins, 5, "five spins");
    }

    function _paidSecondCommit(
        SofamonMinter minter,
        address feeTo,
        address caller,
        address recipient,
        uint256 firstTicket
    ) internal {
        uint256 price = 1 ether;
        uint256 ticket2 = _commit(minter, caller, recipient, 1, price);
        assertTrue(ticket2 != firstTicket, "second ticket");
        _assertTicket(minter, ticket2, recipient);
        assertEq(minter.userNonce(caller), 2, "paid commit consumed nonce 1");
        assertEq(feeTo.balance, price, "fee forwarded once");
        assertEq(caller.balance, 0, "caller paid the full value");
    }
}

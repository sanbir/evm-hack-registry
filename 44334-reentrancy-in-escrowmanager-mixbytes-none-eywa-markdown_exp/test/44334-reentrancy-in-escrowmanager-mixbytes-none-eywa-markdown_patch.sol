// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): EscrowManager.deboost()
// is nonReentrant and refuses a booster id that this lock already removed, matching
// the membership remove EYWA shipped in EscrowManager (MixBytes finding 4, fix
// commit 4f2b045c). Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/44334-reentrancy-in-escrowmanager-mixbytes-none-eywa-markdown.sol";

// Patch verification for finding 44334 (reentrancy / duplicate-id deboost in EscrowManager).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/44334-reentrancy-in-escrowmanager-mixbytes-none-eywa-markdown_exp.sol.
//
// Run offline: forge test --offline -vv
contract NftHolder {
    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onERC721Received.selector;
    }

    function deboostOnce(EscrowManager escrow) external {
        uint256[] memory ids = new uint256[](1);
        ids[0] = 7;
        escrow.deboost(7, ids);
    }
}

contract Finding44334PatchTest is Test {
    /// Same attack, patched EscrowManager: the second pass of booster 1 reverts
    /// `removed`, so coverage is not wiped and votes are not inflated.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.escrow().votes(address(e)), 100 ether, "setup: votes");
        (, uint256 coverageBefore,) = e.escrow().locks(1);
        assertEq(coverageBefore, 100, "setup: coverage");
        assertEq(e.collection().ownerOf(1), address(e.escrow()), "setup: nft in escrow");

        vm.expectRevert(bytes("removed"));
        e.run();

        (, uint256 coverage,) = e.escrow().locks(1);
        assertEq(coverage, 100, "coverage intact");
        assertEq(e.escrow().votes(address(e)), 100 ether, "votes intact");
        assertEq(e.collection().ownerOf(1), address(e.escrow()), "nft still in escrow");
        assertEq(e.votesAfter(), 0, "run did not finish");
    }

    /// An honest holder can still deboost one booster: coverage falls by that
    /// booster's value and the NFT leaves the escrow.
    function test_patched_singleDeboostStillWorks() public {
        Collection collection = new Collection();
        EscrowManager escrow = new EscrowManager(collection);
        NftHolder holder = new NftHolder();
        collection.mint(address(escrow), 7);
        escrow.setBooster(7, 25);
        escrow.openLock(address(holder), 7, 100 ether, 100);
        uint256 beforeVotes = escrow.votes(address(holder));
        holder.deboostOnce(escrow);
        (, uint256 coverage,) = escrow.locks(7);
        assertEq(beforeVotes, 100 ether, "start");
        assertEq(coverage, 75, "one booster removed");
        assertLt(escrow.votes(address(holder)), 200 ether, "no 100x jump");
        assertEq(collection.ownerOf(7), address(holder), "nft left the escrow");
    }
}

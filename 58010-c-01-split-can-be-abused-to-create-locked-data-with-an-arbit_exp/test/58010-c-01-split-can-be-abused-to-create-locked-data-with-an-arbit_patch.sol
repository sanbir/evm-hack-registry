// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VotingEscrow.split() now
// requires `_amount <= locked amount` before computing `value - _splitAmount`, as the
// Pashov audit recommended. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import {Exploit, VotingEscrow, MiniToken, MarkerToken} from
    "../patch/src/test/58010-c-01-split-can-be-abused-to-create-locked-data-with-an-arbit.sol";

// Patch verification for finding 58010 (KittenSwap C-01, split with an arbitrary amount).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/58010-c-01-split-can-be-abused-to-create-locked-data-with-an-arbit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58010PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    string internal constant REASON = "Split amount exceeds locked";

    /// Same attack, patched split(): splitting 100x the locked amount reverts, so no
    /// veNFT with an inflated locked.amount is ever minted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        VotingEscrow ve = e.vuln();
        MiniToken kitten = e.token();
        MarkerToken marker = e.marker();

        vm.expectRevert(bytes(REASON));
        e.run();

        // Nothing was created from thin air: no split NFTs, no inflated lock, no harm recorded.
        assertEq(ve.tokenId(), 0, "no veNFT minted (the whole run rolled back)");
        assertEq(e.inflatedAmount(), 0, "no inflated locked amount");
        assertEq(e.mintedFromNothing(), 0, "no ve balance conjured");
        assertEq(marker.balanceOf(SINK), 0, "no harm recorded at SINK");
        // The honest lockers' backing is untouched.
        assertEq(kitten.balanceOf(address(ve)), 100_000e18, "escrow keeps honest lockers' KITTEN");
    }

    /// An honest split still works: 100 locked -> 70 + 30, the original NFT is burned and
    /// emptied, and the two parts add up to exactly what was locked.
    function test_patched_honestSplitPreservesLockedTotal() public {
        (MiniToken kitten, VotingEscrow ve, uint256 id) = _lock(100e18);

        (uint256 t1, uint256 t2) = ve.split(id, 30e18);

        (int128 a0, uint256 e0) = ve.locked(id);
        (int128 a1, uint256 e1) = ve.locked(t1);
        (int128 a2, uint256 e2) = ve.locked(t2);
        assertEq(a0, 0, "old lock cleared");
        assertEq(e0, 0, "old lock end cleared");
        assertEq(ve.ownerOf(id), address(0), "old NFT burned");
        assertEq(a1, 70e18, "token1 keeps the remainder");
        assertEq(a2, 30e18, "token2 gets the split amount");
        assertEq(int256(a1) + int256(a2), 100e18, "split conserves the locked total");
        assertEq(e1, block.timestamp + 2 * 365 * 86400, "token1 max lock");
        assertEq(e2, e1, "token2 max lock");
        assertEq(ve.ownerOf(t1), address(this), "token1 owned by splitter");
        assertEq(ve.ownerOf(t2), address(this), "token2 owned by splitter");
        assertEq(kitten.balanceOf(address(ve)), 100e18, "escrow balance unchanged");
    }

    /// The bound is exact: splitting the whole lock is allowed (token1 ends at 0), one wei
    /// more reverts, and an `_amount` that the int128 cast would truncate is rejected too.
    function test_patched_splitBoundIsExact() public {
        (, VotingEscrow ve, uint256 id) = _lock(100e18);

        vm.expectRevert(bytes(REASON));
        ve.split(id, 100e18 + 1);

        // 2**128 + 1 would cast to int128(1) and pass a signed check; the uint check rejects it.
        vm.expectRevert(bytes(REASON));
        ve.split(id, (uint256(1) << 128) + 1);

        (uint256 t1, uint256 t2) = ve.split(id, 100e18);
        (int128 a1,) = ve.locked(t1);
        (int128 a2,) = ve.locked(t2);
        assertEq(a1, 0, "token1 empty, never negative");
        assertEq(a2, 100e18, "token2 carries exactly the locked amount");
    }

    function _lock(uint256 amount) internal returns (MiniToken kitten, VotingEscrow ve, uint256 id) {
        kitten = new MiniToken("Kitten", "KITTEN");
        ve = new VotingEscrow(kitten);
        kitten.mint(address(this), amount);
        kitten.approve(address(ve), type(uint256).max);
        id = ve.create_lock(amount, 7 * 86400);
    }
}

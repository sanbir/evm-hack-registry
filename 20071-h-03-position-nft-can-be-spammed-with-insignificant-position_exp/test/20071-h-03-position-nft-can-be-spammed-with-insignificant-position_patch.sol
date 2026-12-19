// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: memorializePositions carries mayInteract, the gate Ajna added in
// ajna-core commit d3106d0 (#817). The Exploit and the attack it runs are unchanged.
import "../patch/src/test/20071-h-03-position-nft-can-be-spammed-with-insignificant-position.sol";

// The control (the same spam succeeds on the original code) is the PoC's own test,
// test/20071-h-03-position-nft-can-be-spammed-with-insignificant-position_exp.sol.
//
// Run offline:
// forge test --offline -vv
contract AjnaPositionSpamPatchTest is Test {
    /// Same attack, patched PositionManager: a non-owner call reverts NoAuth, so the
    /// victim's position set stays empty and the owner can still burn the NFT.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        PositionManager pm = exp.pm();
        Victim victim = exp.victim();
        uint256 tokenId = exp.tokenId();

        assertEq(pm.ownerOf(tokenId), address(victim), "victim owns the NFT");
        assertEq(pm.getPositionIndexesLength(tokenId), 0, "precondition: empty");
        assertFalse(pm.isApprovedOrOwner(address(exp), tokenId), "griefer is not approved");

        vm.expectRevert(PositionManager.NoAuth.selector);
        exp.run();

        assertEq(pm.getPositionIndexesLength(tokenId), 0, "no positions attached");
        uint256[] memory idxs = victim.indexes();
        (uint256 stillWithVictim,) = exp.pool().lenderInfo(idxs[0], address(victim));
        (uint256 movedToManager,) = exp.pool().lenderInfo(idxs[0], address(pm));
        assertEq(stillWithVictim, 1, "victim LP was not taken");
        assertEq(movedToManager, 0, "manager received no LP");

        victim.tryBurn(tokenId);
        assertFalse(victim.lastBurnReverted(), "owner can still burn the empty NFT");
    }

    /// An owner, and an address the owner approves, can still memorialize. A stranger cannot.
    function test_patched_ownerAndApprovedCanMemorialize() public {
        MockPool pool = new MockPool();
        PositionManager pm = new PositionManager();
        Victim victim = new Victim(pool, pm);
        uint256 id = victim.setup(3);
        uint256[] memory idxs = victim.indexes();
        MemorializePositionsParams memory p = MemorializePositionsParams({tokenId: id, indexes: idxs});

        address stranger = address(0xBEEF);
        vm.expectRevert(PositionManager.NoAuth.selector);
        vm.prank(stranger);
        pm.memorializePositions(p);
        assertEq(pm.getPositionIndexesLength(id), 0, "stranger attached nothing");

        vm.prank(address(victim));
        pm.memorializePositions(p);
        assertEq(pm.getPositionIndexesLength(id), 3, "owner memorialized 3 buckets");
        (uint256 left,) = pool.lenderInfo(idxs[0], address(victim));
        (uint256 held,) = pool.lenderInfo(idxs[0], address(pm));
        assertEq(left, 0, "owner LP left the lender");
        assertEq(held, 1, "manager holds the memorialized LP");

        Victim victim2 = new Victim(pool, pm);
        uint256 id2 = victim2.setup(2);
        uint256[] memory idxs2 = victim2.indexes();
        MemorializePositionsParams memory p2 = MemorializePositionsParams({tokenId: id2, indexes: idxs2});
        vm.prank(address(victim2));
        pm.approve(stranger, id2);
        vm.prank(stranger);
        pm.memorializePositions(p2);
        assertEq(pm.getPositionIndexesLength(id2), 2, "approved operator memorialized 2 buckets");
        (uint256 left2,) = pool.lenderInfo(idxs2[0], address(victim2));
        assertEq(left2, 0, "approved call moved the second lender's LP");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.mergeLot claims the
// yield of both input lots, and pays it to the caller, before SplitMerge.merge burns
// their NFTs. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/66735-stbl-ess-nft-vault1-vault-mergelot-skips-yield-claim-before.sol";

// Patch verification for finding 66735 (mergeLot burns the NFTs before the yield is claimed).
// The control (the yield is stranded on the original code) is the PoC's own test,
// test/66735-stbl-ess-nft-vault1-vault-mergelot-skips-yield-claim-before_exp.sol.
//
// Run offline: cd 66735-stbl-ess-nft-vault1-vault-mergelot-skips-yield-claim-before_exp && forge test --offline -vv
contract Finding66735PatchTest is Test {
    uint256 constant LOT_A = 11;
    uint256 constant LOT_B = 12;

    /// Same attack, patched Vault: mergeLot pays out the 40 before the burn, so the
    /// PoC's own check that the 40 is still stranded on NFT 11 fails and run() reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Reward reward = e.reward();
        YieldDistributor dist = e.dist();

        vm.expectRevert(bytes("still earned"));
        e.run();

        // Whole run rolled back: no reward is locked in the distributor and the owner
        // keeps its 40.
        assertEq(reward.balanceOf(address(dist)), 0, "nothing locked in the distributor");
        assertEq(reward.balanceOf(address(e)), 40 ether, "owner keeps the 40");
        assertEq(dist.earned(e.NFT_A()), 0, "nothing earned and stranded");
        assertFalse(e.yld().disabled(e.NFT_A()), "nothing burned");
    }

    /// The same merge as the exploit, without the PoC's bug assertions: the accrued 40
    /// reaches the lot owner and the distributor is left empty.
    function test_patched_mergePaysAccruedYieldToOwner() public {
        (Reward reward, YLD yld, YieldDistributor dist, Vault vault) = _deploy();
        address owner = makeAddr("lotOwner");
        reward.mint(address(this), 40 ether);
        reward.approve(address(dist), 40 ether);
        dist.distribute(LOT_A, 40 ether);
        assertEq(dist.earned(LOT_A), 40 ether, "accrued");

        vm.prank(owner);
        uint256 merged = vault.mergeLot(LOT_A, LOT_B);

        assertEq(reward.balanceOf(owner), 40 ether, "owner received the 40");
        assertEq(reward.balanceOf(address(dist)), 0, "distributor empty");
        assertEq(reward.balanceOf(address(vault)), 0, "vault keeps nothing");
        assertEq(dist.earned(LOT_A), 0, "nothing stranded on the burned id");
        assertEq(dist.earned(merged), 0, "new nft starts clean");
        assertTrue(yld.disabled(LOT_A), "lot A burned");
        assertTrue(yld.disabled(LOT_B), "lot B burned");
        assertEq(vault.lastMerged(), merged, "lastMerged recorded");
    }

    /// Merging lots with no accrued yield still works and mints a new id.
    function test_patched_mergeWithoutYieldStillWorks() public {
        (Reward reward, YLD yld, YieldDistributor dist, Vault vault) = _deploy();
        uint256 merged = vault.mergeLot(LOT_A, LOT_B);
        assertEq(merged, 1, "first minted id");
        assertEq(vault.lastMerged(), 1, "lastMerged recorded");
        assertTrue(yld.disabled(LOT_A) && yld.disabled(LOT_B), "inputs burned");
        assertFalse(yld.disabled(merged), "merged id live");
        assertEq(reward.balanceOf(address(this)), 0, "nothing paid");
        assertEq(dist.earned(merged), 0, "merged earned 0");
    }

    function _deploy() internal returns (Reward reward, YLD yld, YieldDistributor dist, Vault vault) {
        reward = new Reward();
        yld = new YLD();
        dist = new YieldDistributor(reward, yld);
        Issuer issuer = new Issuer(dist);
        SplitMerge splitMerge = new SplitMerge(yld, issuer);
        vault = new Vault(splitMerge);
    }
}

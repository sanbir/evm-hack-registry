// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Rewards counts each
// curator's epoch shares once in claimUndistributedRewards. Everything else is
// byte-for-byte the vulnerable file, including RewardsFixed and Exploit.
import "../patch/src/test/61233-incorrect-summation-of-curator-shares-in-claimundistributedr.sol";

// Patch verification for finding 61233 (curator shares summed once per owned vault).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61233-incorrect-summation-of-curator-shares-in-claimundistributedr_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61233PatchTest is Test {
    address internal constant OPERATOR = address(uint160(0x0A0));
    address internal constant CURATOR = address(uint160(0xC0A));
    uint256 internal constant EPOCH = 3;

    /// Same attack, patched Rewards: the two-vault curator is counted once, so
    /// lastTotalShares is 7,000 and the exploit's 8,000 bp check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token token = e.token();
        Rewards rewards = e.rewards();

        vm.expectRevert(bytes("shares"));
        e.run();

        // run() rolled back: nothing minted, nothing claimed, nothing left locked.
        assertEq(token.balanceOf(address(rewards)), 0, "rewards holds no leftover");
        assertEq(e.locked(), 0, "locked stays 0");
        assertEq(e.totalShares(), 0, "run did not record the buggy 8000");
        assertEq(e.distributorPaid(), 0, "distributor was not paid the short 2000");
        assertEq(token.balanceOf(OPERATOR), 0, "operator not paid from a completed run");
        assertEq(token.balanceOf(CURATOR), 0, "curator not paid from a completed run");
        assertEq(rewards.lastTotalShares(), 0, "claim rolled back with the revert");
    }

    /// Honest claim with one curator owning two vaults pays the full undistributed
    /// remainder, then every stored share can still be claimed and the contract empties.
    function test_patched_claimCountsCuratorOnceAndPaysShares() public {
        Token token = new Token();
        VaultTokenized vault1 = new VaultTokenized(CURATOR);
        VaultTokenized vault2 = new VaultTokenized(CURATOR);
        Rewards rewards = new Rewards(token, address(this), OPERATOR, CURATOR, vault1, vault2);
        rewards.seed(EPOCH);
        token.mint(address(rewards), 10_000 ether);

        rewards.claimUndistributedRewards(EPOCH);

        assertEq(rewards.lastTotalShares(), 7000, "curator counted once: 7000 bp");
        assertEq(token.balanceOf(address(this)), 3000 ether, "distributor paid the fair 3000");
        assertEq(token.balanceOf(address(rewards)), 7000 ether, "distributed 7000 remains for claimants");

        rewards.claimShare(EPOCH, 0, OPERATOR);
        rewards.claimShare(EPOCH, 1, address(vault1));
        rewards.claimShare(EPOCH, 1, address(vault2));
        rewards.claimShare(EPOCH, 2, CURATOR);

        assertEq(token.balanceOf(OPERATOR), 2000 ether, "operator share");
        assertEq(token.balanceOf(address(vault1)), 2000 ether, "vault 1 share");
        assertEq(token.balanceOf(address(vault2)), 2000 ether, "vault 2 share");
        assertEq(token.balanceOf(CURATOR), 1000 ether, "curator share");
        assertEq(token.balanceOf(address(this)), 3000 ether, "distributor keeps 3000");
        assertEq(token.balanceOf(address(rewards)), 0, "nothing locked");
    }
}

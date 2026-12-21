// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): claim() forwards
// token.balanceOf(address(this)) after getRewardForUser, matching Dolomite
// commit d0a638a. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/55624-infravaults-permissionless-reward-claiming-can-allow-anyone.sol";

// Patch verification for finding 55624 (permissionless getRewardForUser strands
// rewards on the MetaVault). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/55624-infravaults-permissionless-reward-claiming-can-allow-anyone_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55624PatchTest is Test {
    address internal constant OWNER = address(0xBEEF);

    /// Same attack, patched MetaVault: the stranger still pushes 1000 onto the
    /// vault, but claim() forwards the vault's token balance, so the exploit's
    /// "rewards not stuck" check fails and the owner holds the 1000.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("rewards not stuck in the metavault"));
        e.run();

        // run() rolled back with the revert. Replay the same calls the exploit
        // makes and assert the owner, not the vault, holds the rewards.
        Exploit replay = new Exploit();
        replay.infra().seed(address(replay.meta()), 1000 ether);
        replay.infra().getRewardForUser(address(replay.meta()));
        replay.meta().claim();
        assertEq(replay.token().balanceOf(address(replay.meta())), 0, "vault swept");
        assertEq(replay.token().balanceOf(OWNER), 1000 ether, "owner received 1000");
        assertEq(replay.meta().forwarded(), 1000 ether, "claim forwarded 1000");
    }

    /// Honest claim still works: without a stranger call, claim() pays the
    /// owner the 1000 that getRewardForUser just credited to the vault.
    function test_patched_ownerCanClaimAccruedRewards() public {
        Reward token = new Reward();
        InfraredVault infra = new InfraredVault(token);
        InfraredBGTMetaVault meta = new InfraredBGTMetaVault(infra, token, OWNER);

        infra.seed(address(meta), 1000 ether);
        assertEq(infra.earned(address(meta)), 1000 ether, "claimable");
        meta.claim();
        assertEq(token.balanceOf(OWNER), 1000 ether, "owner claimed 1000");
        assertEq(token.balanceOf(address(meta)), 0, "vault empty");
        assertEq(meta.forwarded(), 1000 ether, "forwarded once");
        assertEq(infra.earned(address(meta)), 0, "accounting cleared");
    }
}

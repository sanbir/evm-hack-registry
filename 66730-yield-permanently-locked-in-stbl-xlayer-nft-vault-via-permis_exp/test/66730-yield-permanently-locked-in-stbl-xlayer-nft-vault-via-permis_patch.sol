// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): YieldDistributor.claim
// requires msg.sender == vault, the restriction STBL shipped on
// STBL_XLayer_Asset_YieldDistributor.claim. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/66730-yield-permanently-locked-in-stbl-xlayer-nft-vault-via-permis.sol";

// Patch verification for finding 66730 (permissionless claim strands yield in the NFT vault).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66730-yield-permanently-locked-in-stbl-xlayer-nft-vault-via-permis_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding66730PatchTest is Test {
    uint256 constant REWARD = 1000 ether;

    /// Same attack, patched distributor: the attacker's direct claim(1) reverts, so
    /// the reward is never pushed to the vault ahead of claimYield.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        RewardToken token = e.token();
        YieldDistributor distributor = e.distributor();

        vm.expectRevert(bytes("vault"));
        e.run();

        // Nothing was stranded: the vault holds no reward tokens and the manager was
        // never short-changed by a pre-claim.
        assertEq(token.balanceOf(address(e.vault())), 0, "vault holds nothing");
        assertEq(token.balanceOf(address(e.manager())), 0, "manager untouched");
        assertEq(e.stranded(), 0, "no stranded record");
        assertEq(e.managerGot(), 0, "no claimYield ran");
        assertEq(distributor.earned(1), 0, "run() fully rolled back");
        assertEq(e.vault().lastPaid(), 0, "lastPaid untouched");
    }

    /// The supported flow still works: rewards funded for the vault's NFT are collected
    /// through claimYield and the wrapper manager receives the full amount, while a
    /// direct claim by anyone else reverts and leaves the pending reward intact.
    function test_patched_claimYieldPaysManager() public {
        RewardToken token = new RewardToken();
        YToken ytoken = new YToken();
        YieldDistributor distributor = new YieldDistributor(token, ytoken);
        Manager manager = new Manager();
        NftVault vault = new NftVault(token, distributor, address(manager), 1);
        distributor.setVault(address(vault));
        ytoken.mint(address(vault), 1);

        token.mint(address(this), REWARD);
        token.approve(address(distributor), REWARD);
        distributor.fund(1, REWARD);

        // An outside caller cannot pre-claim; the reward stays pending.
        vm.prank(makeAddr("stranger"));
        vm.expectRevert(bytes("vault"));
        distributor.claim(1);
        assertEq(distributor.earned(1), REWARD, "reward still pending");

        uint256 paid = manager.collect(vault, 0);
        assertEq(paid, REWARD, "manager paid");
        assertEq(token.balanceOf(address(manager)), REWARD, "manager holds 1000");
        assertEq(token.balanceOf(address(vault)), 0, "vault empty");
        assertEq(distributor.earned(1), 0, "earned consumed");
        assertEq(vault.lastPaid(), REWARD, "delta measured");

        // A second cycle is collected the same way.
        token.mint(address(this), REWARD);
        token.approve(address(distributor), REWARD);
        distributor.fund(1, REWARD);
        assertEq(manager.collect(vault, 0), REWARD, "second cycle paid");
        assertEq(token.balanceOf(address(manager)), 2 * REWARD, "manager holds 2000");
    }
}

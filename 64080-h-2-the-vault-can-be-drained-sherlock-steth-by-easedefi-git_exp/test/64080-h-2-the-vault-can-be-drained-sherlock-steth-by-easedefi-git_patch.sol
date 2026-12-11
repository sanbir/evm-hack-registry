// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StNXM._stakeNxm() requires
// `stakingNFT.ownerOf(tokenId) == address(this)` right after `pool.depositTo(...)`, the
// fix EaseDeFi shipped in stNXM-Contracts commit beea701. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/64080-h-2-the-vault-can-be-drained-sherlock-steth-by-easedefi-git.sol";

// Patch verification for finding 64080 (H-2: the vault can be drained via stakeNxm).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64080-h-2-the-vault-can-be-drained-sherlock-steth-by-easedefi-git_exp.sol.
//
// Run offline: cd 64080-h-2-the-vault-can-be-drained-sherlock-steth-by-easedefi-git_exp && forge test --offline -vv
contract StNxmVaultDrainPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant ATTACKER_TOKEN_ID = 105;
    uint256 internal constant TRANCHE = 8;
    uint256 internal constant AMOUNT = 1000 ether;

    struct Nexus {
        NxmToken nxm;
        TokenController tc;
        WNxm wNxm;
        NxmMaster master;
        StakingNFT nft;
        StakingPool pool;
    }

    function _nexus() internal returns (Nexus memory n) {
        n.nxm = new NxmToken();
        n.tc = new TokenController(n.nxm);
        n.wNxm = new WNxm(n.nxm);
        n.master = new NxmMaster(payable(address(n.tc)));
        n.nft = new StakingNFT();
        n.pool = new StakingPool(n.nxm, n.tc, n.nft);
    }

    function _vault(Nexus memory n, uint256 seedTokenId) internal returns (StNXM v) {
        v = new StNXM(
            IWNXM(address(n.wNxm)),
            IERC20(address(n.nxm)),
            INxmMaster(address(n.master)),
            IStakingNFT(address(n.nft)),
            seedTokenId,
            address(n.pool)
        );
    }

    /// Same Exploit, patched vault: the deposit into the attacker-owned staking NFT is
    /// followed by the ownership check, which reverts and rolls the whole run back.
    /// The same calls are then replayed step by step to show the vault keeps its funds.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("Token is not owned by stNXM vault."));
        e.run();
        assertEq(e.stolen(), 0, "exploit recorded no theft");
        assertEq(e.vaultAddr(), address(0), "whole run rolled back");

        // Replay the identical steps with this test as the (malicious) vault owner.
        Nexus memory n = _nexus();
        StNXM vault = _vault(n, ATTACKER_TOKEN_ID);
        n.nft.mintTo(ATTACKER, ATTACKER_TOKEN_ID);
        n.nft.approveFrom(ATTACKER, address(vault), ATTACKER_TOKEN_ID);
        n.wNxm.mintTo(address(vault), AMOUNT);

        vm.expectRevert(bytes("Token is not owned by stNXM vault."));
        vault.stakeNxm(AMOUNT, TRANCHE, ATTACKER_TOKEN_ID);

        // Nothing was staked into the attacker's position, so withdrawing it pays 0.
        assertEq(n.pool.stakeOf(ATTACKER_TOKEN_ID), 0, "no stake credited to attacker NFT");
        n.pool.withdraw(ATTACKER_TOKEN_ID);
        assertEq(n.nxm.balanceOf(ATTACKER), 0, "attacker gets no NXM");
        assertEq(n.wNxm.balanceOf(address(vault)), AMOUNT, "vault keeps its 1000 wNXM");
        assertEq(n.nxm.balanceOf(address(vault)), 0, "no NXM left unwrapped");
        vm.expectRevert();
        vault.tokenIdToTranches(ATTACKER_TOKEN_ID, 0); // no tranche booked for the attacker's NFT
    }

    /// Honest owner flow: staking into a staking NFT the vault owns still works, books the
    /// tranche once per tranche id, and a later withdrawal pays the stake back to the vault.
    function test_patched_stakeIntoVaultOwnedTokenStillWorks() public {
        uint256 vaultToken = 200;
        Nexus memory n = _nexus();
        StNXM vault = _vault(n, vaultToken);
        n.nft.mintTo(address(vault), vaultToken);
        n.wNxm.mintTo(address(vault), AMOUNT);

        vault.stakeNxm(600 ether, TRANCHE, vaultToken);
        vault.stakeNxm(300 ether, TRANCHE, vaultToken); // same tranche: not booked twice
        vault.stakeNxm(100 ether, TRANCHE + 1, vaultToken); // new tranche: appended

        assertEq(n.pool.stakeOf(vaultToken), AMOUNT, "full stake on the vault's token");
        assertEq(n.wNxm.balanceOf(address(vault)), 0, "all wNXM unwrapped and staked");
        assertEq(vault.tokenIdToTranches(vaultToken, 0), TRANCHE, "first tranche booked");
        assertEq(vault.tokenIdToTranches(vaultToken, 1), TRANCHE + 1, "second tranche booked");
        vm.expectRevert();
        vault.tokenIdToTranches(vaultToken, 2); // tranche 8 was not duplicated

        n.pool.withdraw(vaultToken);
        assertEq(n.nxm.balanceOf(address(vault)), AMOUNT, "stake returns to the vault");
    }

    /// The owner gate is unchanged: a non-owner still cannot call stakeNxm.
    function test_patched_onlyOwnerStillEnforced() public {
        uint256 vaultToken = 200;
        Nexus memory n = _nexus();
        StNXM vault = _vault(n, vaultToken);
        n.nft.mintTo(address(vault), vaultToken);
        n.wNxm.mintTo(address(vault), AMOUNT);

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("only owner"));
        vault.stakeNxm(AMOUNT, TRANCHE, vaultToken);
    }
}

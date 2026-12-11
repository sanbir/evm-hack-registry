// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the unstaking vault keeps
// a per-asset total of the backing reserved for pending withdrawal requests, and
// ElytraDepositPoolV1._getUnstakingVaultBalance subtracts it, so getTotalAssetTVL no
// longer counts assets whose elyHYPE shares were already burned (Pashov C-03,
// Option A). Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import "../patch/src/test/63543-c-03-tvl-errors-by-including-pending-withdrawal-assets-pasho.sol";

// Patch verification for finding 63543 (Elytra C-03). The control (the attack succeeds
// on the original code) is the PoC's own test,
// test/63543-c-03-tvl-errors-by-including-pending-withdrawal-assets-pasho_exp.sol.
//
// Run: forge test --offline -vv
contract ElytraTVLPendingWithdrawalPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant USER_A = 0x000000000000000000000000000000000000aaaa;
    address internal constant USER_B = 0x000000000000000000000000000000000000BbBB;

    /// Same attack, patched pool: the price stays 1.5 after A's request, B redeems only
    /// the fair 6e18, so the run's own `require(buggyReceived > fairReceived)` reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("no price manipulation"));
        e.run();

        // The revert rolls the whole run back: no pool, no stolen HYPE.
        assertEq(e.attackerHype(), 0, "attacker holds no STOLEN-HYPE");
        assertEq(e.poolAddr(), address(0), "run rolled back");

        // Replay the run's steps outside the require to show the numbers on the patched code.
        (MiniToken hype, MiniShareToken ely, ElytraUnstakingVault vault, ElytraDepositPoolV1 pool) = _deploy();
        ely.mint(USER_A, 6e18);
        ely.mint(ATTACKER, 4e18);
        assertEq(pool.getElyAssetPrice(), 1.5e18, "initial price 1.5");

        pool.requestWithdrawal(USER_A, 6e18); // burns 6e18, parks 9e18 in the vault
        assertEq(vault.pendingOf(USER_A), 9e18, "A owed 9e18");
        assertEq(vault.pendingAssets(address(hype)), 9e18, "9e18 reserved for pending requests");
        assertEq(pool.getTotalAssetTVL(address(hype)), 6e18, "TVL = pool 6e18, reserve excluded");
        assertEq(pool.getElyAssetPrice(), 1.5e18, "price stays 1.5, not 3.75");

        vm.prank(ATTACKER);
        uint256 received = pool.withdraw(4e18);
        assertEq(received, 6e18, "attacker redeems only the fair 6e18, not 15e18");
        assertEq(hype.balanceOf(address(vault)), 9e18, "reserve untouched");

        uint256 paidA = vault.completeWithdrawal(address(hype), USER_A);
        assertEq(paidA, 9e18, "pending withdrawer paid in full");
        assertEq(hype.balanceOf(USER_A), 9e18, "A received 9e18");
        assertEq(vault.pendingAssets(address(hype)), 0, "reservation released");
    }

    /// Honest flow: requests and redemptions keep the price at 1.5 and every holder is
    /// paid their fair share; once a request is paid its reservation is released.
    function test_patched_withdrawalsPayFairShare() public {
        (MiniToken hype, MiniShareToken ely, ElytraUnstakingVault vault, ElytraDepositPoolV1 pool) = _deploy();
        ely.mint(USER_A, 6e18);
        ely.mint(USER_B, 4e18);

        pool.requestWithdrawal(USER_A, 2e18); // 3e18 to the vault
        assertEq(pool.getElyAssetPrice(), 1.5e18, "price after first request");
        pool.requestWithdrawal(USER_A, 4e18); // 6e18 more
        assertEq(vault.pendingAssets(address(hype)), 9e18, "both requests reserved");
        assertEq(pool.getElyAssetPrice(), 1.5e18, "price after second request");

        assertEq(vault.completeWithdrawal(address(hype), USER_A), 9e18, "A paid 9e18");
        assertEq(vault.pendingAssets(address(hype)), 0, "reservation released");
        assertEq(pool.getTotalAssetTVL(address(hype)), 6e18, "TVL = remaining pool assets");
        assertEq(pool.getElyAssetPrice(), 1.5e18, "price after completion");

        vm.prank(USER_B);
        assertEq(pool.withdraw(4e18), 6e18, "B redeems 4e18 for 6e18");
        assertEq(hype.balanceOf(USER_B), 6e18, "B received 6e18");
        assertEq(hype.balanceOf(address(pool)), 0, "pool emptied exactly");
    }

    /// Assets in the unstaking vault that back no pending request (e.g. funds returned
    /// there by a strategy) still count toward TVL: only the reserved part is excluded.
    function test_patched_unreservedVaultAssetsStillCountInTVL() public {
        (MiniToken hype, MiniShareToken ely, ElytraUnstakingVault vault, ElytraDepositPoolV1 pool) = _deploy();
        ely.mint(USER_A, 6e18);
        ely.mint(USER_B, 4e18);

        pool.requestWithdrawal(USER_A, 6e18); // 9e18 reserved in the vault
        hype.mint(address(vault), 2e18);       // 2e18 unreserved assets land in the vault
        assertEq(pool.getTotalAssetTVL(address(hype)), 8e18, "6e18 pool + 2e18 unreserved vault assets");
        assertEq(pool.getElyAssetPrice(), 2e18, "B's 4e18 shares back 8e18");

        assertEq(vault.completeWithdrawal(address(hype), USER_A), 9e18, "A still paid in full");
        assertEq(pool.getTotalAssetTVL(address(hype)), 8e18, "TVL unchanged by the payout");
    }

    function _deploy()
        internal
        returns (MiniToken hype, MiniShareToken ely, ElytraUnstakingVault vault, ElytraDepositPoolV1 pool)
    {
        hype = new MiniToken("Hyperliquid HYPE", "HYPE");
        ely = new MiniShareToken("Elytra HYPE", "elyHYPE");
        ElytraConfig config = new ElytraConfig();
        vault = new ElytraUnstakingVault();
        pool = new ElytraDepositPoolV1(address(config), address(ely), address(hype));
        config.setContract(ElytraConstants.ELYTRA_UNSTAKING_VAULT, address(vault));
        hype.mint(address(pool), 15e18); // 15e18 HYPE backing 10e18 elyHYPE: price 1.5
    }
}

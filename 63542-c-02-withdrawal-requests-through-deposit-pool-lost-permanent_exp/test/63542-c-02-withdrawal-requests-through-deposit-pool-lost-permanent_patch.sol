// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ElytraUnstakingVaultV1 gains
// requestWithdrawalForUser(user, asset, amount), which records the given user as the
// request owner, and ElytraDepositPoolV1.requestWithdrawal calls it with the real user
// (its msg.sender), as Pashov's recommendation for C-02 asks. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import {
    Exploit,
    MockERC20,
    ElytraConfig,
    ElytraUnstakingVaultV1,
    ElytraDepositPoolV1,
    ElytraConstants
} from "../patch/src/test/63542-c-02-withdrawal-requests-through-deposit-pool-lost-permanent.sol";

// Patch verification for finding 63542 (C-02, Elytra: withdrawal requests through the
// deposit pool are owned by the pool, so the user can never complete them).
// The control (the user's withdrawal is locked on the original code) is the PoC's own
// test, test/63542-c-02-withdrawal-requests-through-deposit-pool-lost-permanent_exp.sol.
//
// Run offline: forge test --offline -vv
contract WithdrawalRequestLostPermanentlyPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    uint256 internal constant WITHDRAW_AMOUNT = 6 ether;

    /// Same run, patched pool + vault: the request is owned by the user, the user's
    /// completeWithdrawal pays out, so the run's check that the pool owns the request
    /// fails and nothing is recorded as locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("request not owned by pool"));
        e.run();

        // The whole run was rolled back: no LOCKED-HYPE marked, no request recorded as pool-owned.
        assertEq(e.sinkMarkerBalance(), 0, "nothing marked as locked");
        assertEq(e.lockedInVault(), 0, "no locked amount recorded");
        assertEq(e.recordedRequestUser(), address(0), "no pool-owned request");
        assertFalse(e.userCompleteReverted(), "no failed completion recorded");
    }

    /// The flow the exploit walks, step by step on the patched contracts: the user
    /// requests through the pool, is recorded as the owner, completes, and gets the
    /// 6e18 underlying back; the vault ends empty and the elyAsset is burned.
    function test_patched_userCompletesWithdrawalThroughPool() public {
        address user = address(0xBEEF);
        (MockERC20 ely, MockERC20 hype, ElytraUnstakingVaultV1 vault, ElytraDepositPoolV1 pool) = _deploy();
        ely.mint(user, WITHDRAW_AMOUNT);

        vm.startPrank(user);
        ely.approve(address(pool), WITHDRAW_AMOUNT);
        uint256 requestId = pool.requestWithdrawal(address(hype), WITHDRAW_AMOUNT);

        (address owner, address asset, uint256 elyAmt, uint256 assetAmt,, bool completed) =
            vault.withdrawalRequests(requestId);
        assertEq(owner, user, "request owned by the real user");
        assertTrue(owner != address(pool), "not by the pool");
        assertEq(asset, address(hype), "asset");
        assertEq(elyAmt, WITHDRAW_AMOUNT, "elyAsset amount");
        assertEq(assetAmt, WITHDRAW_AMOUNT, "asset amount");
        assertFalse(completed, "pending");
        assertEq(ely.totalSupply(), 0, "elyAsset burned on request");

        uint256 paid = vault.completeWithdrawal(requestId);
        vm.stopPrank();

        assertEq(paid, WITHDRAW_AMOUNT, "paid 6e18");
        assertEq(hype.balanceOf(user), WITHDRAW_AMOUNT, "user received the underlying");
        assertEq(hype.balanceOf(address(vault)), 0, "nothing locked in the vault");
        console2.log("user received underlying (wei)");
        console2.log(hype.balanceOf(user));

        // Only the owner can complete, and only once.
        vm.expectRevert(bytes("already completed"));
        vm.prank(user);
        vault.completeWithdrawal(requestId);
    }

    /// The owner check still protects requests: the pool (or anyone else) cannot complete
    /// a user's request, and a direct vault request is still owned by its caller.
    function test_patched_ownerCheckAndDirectRequestStillWork() public {
        address user = address(0xBEEF);
        address other = address(0xCAFE);
        (MockERC20 ely, MockERC20 hype, ElytraUnstakingVaultV1 vault, ElytraDepositPoolV1 pool) = _deploy();
        hype.mint(address(vault), WITHDRAW_AMOUNT); // room for a second payout
        ely.mint(user, WITHDRAW_AMOUNT);
        ely.mint(other, WITHDRAW_AMOUNT);

        vm.startPrank(user);
        ely.approve(address(pool), WITHDRAW_AMOUNT);
        uint256 viaPool = pool.requestWithdrawal(address(hype), WITHDRAW_AMOUNT);
        vm.stopPrank();

        vm.prank(address(pool));
        vm.expectRevert(bytes("not request owner"));
        vault.completeWithdrawal(viaPool);

        vm.prank(other);
        vm.expectRevert(bytes("not request owner"));
        vault.completeWithdrawal(viaPool);

        // Direct request on the vault: recorded for the caller, as before.
        vm.startPrank(other);
        ely.approve(address(vault), WITHDRAW_AMOUNT);
        uint256 direct = vault.requestWithdrawal(address(hype), WITHDRAW_AMOUNT);
        (address owner,,,,,) = vault.withdrawalRequests(direct);
        assertEq(owner, other, "direct request owned by its caller");
        assertEq(vault.completeWithdrawal(direct), WITHDRAW_AMOUNT, "direct request completes");
        vm.stopPrank();

        vm.prank(user);
        assertEq(vault.completeWithdrawal(viaPool), WITHDRAW_AMOUNT, "pool request completes for the user");
        assertEq(hype.balanceOf(user), WITHDRAW_AMOUNT, "user paid");
        assertEq(hype.balanceOf(other), WITHDRAW_AMOUNT, "other paid");
        assertEq(hype.balanceOf(address(vault)), 0, "vault fully paid out");
    }

    function _deploy()
        internal
        returns (MockERC20 ely, MockERC20 hype, ElytraUnstakingVaultV1 vault, ElytraDepositPoolV1 pool)
    {
        ely = new MockERC20("Elytra HYPE", "elyHYPE");
        hype = new MockERC20("Hyperliquid", "HYPE");
        ElytraConfig config = new ElytraConfig();
        vault = new ElytraUnstakingVaultV1(address(ely), address(hype));
        pool = new ElytraDepositPoolV1(address(config));
        config.setElyAsset(address(ely));
        config.setContract(ElytraConstants.ELYTRA_UNSTAKING_VAULT, address(vault));
        pool.setSupportedAsset(address(hype), true);
        hype.mint(address(vault), WITHDRAW_AMOUNT);
    }
}

// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched copy: `_delegateStake` migrates first, then stakes only `amount`, the
// fix Euler shipped in evk-periphery commit 3f6a90f. The Exploit and its run()
// are unchanged, including the require that the migration deposit reverted.
import "../patch/src/test/55523-double-counting-of-the-migrated-stake-mixbytes-none-euler-ma.sol";

// Patch verification for finding 55523 (HookTargetStakeDelegator double-counts
// the migrated stake). The control (the migration deposit reverts on the
// original code) is the PoC's own test,
// test/55523-double-counting-of-the-migrated-stake-mixbytes-none-euler-ma_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55523PatchTest is Test {
    address internal constant OWNER = address(0xA11CE);
    address internal constant ACCOUNT = address(0xACC0);
    uint256 internal constant S = 100e18;
    uint256 internal constant A = 40e18;

    /// Same run, patched hook: the migration deposit succeeds, so run()'s check
    /// that it reverted fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockRewardVault rv = e.rv();
        HookTargetStakeDelegator hook = e.hook();
        ERC20ShareRepresentation erc20 = e.erc20();

        vm.expectRevert(bytes("expected migration DoS from double count"));
        e.run();

        // run() rolled back: constructor state only, no stranded stake, no DoS leftover.
        assertFalse(e.migrationReverted(), "run rolled back");
        assertEq(e.doubleCountedAmount(), 0, "no double-count recorded");
        assertEq(rv.getDelegateStake(OWNER, address(hook)), 0, "owner stake rolled back");
        assertEq(rv.getDelegateStake(ACCOUNT, address(hook)), 0, "account stake rolled back");
        assertEq(erc20.totalSupply(), 0, "no share tokens left minted");
        emit log_string("run() reverted: migration deposit succeeded, DoS check failed");
    }

    /// An honest migration still works: ACCOUNT is funded before the owner is
    /// registered, then funded again, and OWNER is credited exactly S + A.
    /// A later withdraw of A leaves OWNER with S.
    function test_patched_migrationDepositAndWithdrawStillWork() public {
        MockEVC evc = new MockEVC();
        MockEVault eVault = new MockEVault(address(evc));
        MockRewardVaultFactory factory = new MockRewardVaultFactory();
        HookTargetStakeDelegator hook = new HookTargetStakeDelegator(address(eVault), address(factory));
        factory.createRewardVault(address(hook.erc20()));
        MockRewardVault rv = MockRewardVault(address(hook.rewardVault()));
        ERC20ShareRepresentation erc20 = hook.erc20();

        eVault.snapshotDeposit(address(hook), S, ACCOUNT);
        eVault.setBalance(ACCOUNT, S);
        eVault.runCheck(address(hook));
        assertEq(rv.getDelegateStake(ACCOUNT, address(hook)), S, "phase1: ACCOUNT holds S");
        assertEq(rv.getDelegateStake(OWNER, address(hook)), 0, "phase1: OWNER holds nothing");
        assertEq(erc20.totalSupply(), S, "phase1: S share tokens");

        evc.setAccountOwner(ACCOUNT, OWNER);

        eVault.snapshotDeposit(address(hook), A, ACCOUNT);
        eVault.setBalance(ACCOUNT, S + A);
        eVault.runCheck(address(hook));

        assertEq(rv.getDelegateStake(OWNER, address(hook)), S + A, "OWNER credited exactly S + A");
        assertEq(rv.getDelegateStake(ACCOUNT, address(hook)), 0, "ACCOUNT fully migrated");
        assertEq(rv.totalSupply(), S + A, "delegated stake equals shares");
        assertEq(erc20.totalSupply(), S + A, "S + A share tokens minted");
        assertEq(erc20.balanceOf(address(hook)), 0, "hook holds no leftover shares");
        assertEq(erc20.balanceOf(address(rv)), S + A, "reward vault holds the staked shares");

        vm.prank(address(eVault));
        hook.withdraw(A, OWNER, ACCOUNT);
        eVault.setBalance(ACCOUNT, S);
        eVault.runCheck(address(hook));

        assertEq(rv.getDelegateStake(OWNER, address(hook)), S, "withdraw A leaves OWNER with S");
        assertEq(rv.getDelegateStake(ACCOUNT, address(hook)), 0, "ACCOUNT still migrated");
        assertEq(erc20.totalSupply(), S, "share tokens burned down to S");
        assertEq(erc20.balanceOf(address(hook)), 0, "hook still holds no leftover shares");

        emit log_named_uint("OWNER stake after migration deposit", S + A);
        emit log_named_uint("OWNER stake after withdraw A", S);
    }
}

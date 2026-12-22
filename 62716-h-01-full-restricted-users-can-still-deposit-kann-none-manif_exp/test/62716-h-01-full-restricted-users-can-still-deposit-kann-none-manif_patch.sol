// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault._deposit() also
// reverts when the CALLER holds FULL_RESTRICTED_STAKER_ROLE. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62716-h-01-full-restricted-users-can-still-deposit-kann-none-manif.sol";

// Patch verification for finding 62716 (ManifestFinance H-01, FULL-restricted users
// can still deposit). The control (the attack succeeds on the original code) is the
// PoC's own test, test/62716-h-01-full-restricted-users-can-still-deposit-kann-none-manif_exp.sol.
//
// Run offline: forge test --offline -vv
contract FullRestrictedDepositPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant CLEAN_RECEIVER = 0x0000000000000000000000000000000000002222;
    address internal constant ALICE = address(0xA11CE);
    address internal constant BOB = address(0xB0B);

    /// Same attack, patched Vault: the FULL_RESTRICTED caller's deposit to a clean
    /// receiver reverts, so no shares are minted and the whole run() is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        // run() deploys the Vault with its 2nd CREATE (nonce 2), as in the PoC.
        Vault predictedVault = Vault(vm.computeCreateAddress(address(e), 2));

        vm.expectRevert(Vault.OperationNotAllowed.selector);
        e.run();

        // Nothing happened: no deposit, no shares, no harm marker.
        assertFalse(e.buggyDepositSucceeded(), "restricted deposit must not succeed");
        assertEq(e.mintedShares(), 0, "no shares minted");
        assertEq(e.sinkMarkerBalance(), 0, "no harm recorded");
        assertEq(address(predictedVault).code.length, 0, "run() fully rolled back");
    }

    /// The same restricted caller against a standalone patched Vault: the deposit
    /// reverts, the caller keeps its assets and the clean receiver gets no shares.
    function test_patched_restrictedCallerCannotDepositToCleanReceiver() public {
        (MiniToken asset, Vault vault) = _deploy();
        vault.grantRoleForTest(vault.FULL_RESTRICTED_STAKER_ROLE(), ALICE);
        _fundAndApprove(asset, vault, ALICE, 1000 ether);

        vm.prank(ALICE);
        vm.expectRevert(Vault.OperationNotAllowed.selector);
        vault.deposit(1000 ether, CLEAN_RECEIVER);

        assertEq(asset.balanceOf(ALICE), 1000 ether, "caller keeps its assets");
        assertEq(asset.balanceOf(address(vault)), 0, "vault received nothing");
        assertEq(vault.balanceOf(CLEAN_RECEIVER), 0, "no shares to the clean receiver");
        assertEq(vault.totalSupply(), 0, "no shares minted");
    }

    /// An unrestricted user still deposits normally: assets move in, shares are minted
    /// 1:1 on the empty vault, and a second deposit is priced off the existing supply.
    function test_patched_honestDepositStillWorks() public {
        (MiniToken asset, Vault vault) = _deploy();
        _fundAndApprove(asset, vault, ALICE, 1000 ether);
        _fundAndApprove(asset, vault, BOB, 500 ether);

        vm.prank(ALICE);
        assertEq(vault.deposit(1000 ether, ALICE), 1000 ether, "first deposit 1:1");
        // Depositing for another (clean) receiver is still allowed.
        vm.prank(BOB);
        assertEq(vault.deposit(500 ether, CLEAN_RECEIVER), 500 ether, "second deposit 1:1");

        assertEq(vault.balanceOf(ALICE), 1000 ether, "alice shares");
        assertEq(vault.balanceOf(CLEAN_RECEIVER), 500 ether, "receiver shares");
        assertEq(vault.totalSupply(), 1500 ether, "total supply");
        assertEq(vault.totalAssets(), 1500 ether, "total assets");
        assertEq(asset.balanceOf(ALICE), 0, "alice paid");
        assertEq(asset.balanceOf(BOB), 0, "bob paid");
    }

    /// The existing restrictions are unchanged: a SOFT_RESTRICTED caller or receiver is
    /// still blocked, and a clean caller still cannot mint to a FULL_RESTRICTED receiver.
    function test_patched_existingRestrictionsStillApply() public {
        (MiniToken asset, Vault vault) = _deploy();
        _fundAndApprove(asset, vault, ALICE, 3000 ether);

        vault.grantRoleForTest(vault.SOFT_RESTRICTED_STAKER_ROLE(), BOB);
        vm.prank(ALICE);
        vm.expectRevert(Vault.OperationNotAllowed.selector);
        vault.deposit(1000 ether, BOB); // SOFT receiver

        vault.grantRoleForTest(vault.FULL_RESTRICTED_STAKER_ROLE(), CLEAN_RECEIVER);
        vm.prank(ALICE);
        vm.expectRevert(Vault.OperationNotAllowed.selector);
        vault.deposit(1000 ether, CLEAN_RECEIVER); // FULL receiver (blocked in _update)

        vault.grantRoleForTest(vault.SOFT_RESTRICTED_STAKER_ROLE(), ALICE);
        vm.prank(ALICE);
        vm.expectRevert(Vault.OperationNotAllowed.selector);
        vault.deposit(1000 ether, ALICE); // SOFT caller

        assertEq(vault.totalSupply(), 0, "nothing minted");
        assertEq(asset.balanceOf(ALICE), 3000 ether, "alice keeps her assets");
    }

    function _deploy() internal returns (MiniToken asset, Vault vault) {
        asset = new MiniToken("Manifest Asset", "mUSD");
        vault = new Vault(IERC20(address(asset)), "Staked Manifest", "sMANIFEST");
    }

    function _fundAndApprove(MiniToken asset, Vault vault, address who, uint256 amount) internal {
        asset.mint(who, amount);
        vm.prank(who);
        asset.approve(address(vault), type(uint256).max);
    }
}

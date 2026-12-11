// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): WERC7575Vault.withdraw()
// and redeem() revert with ERC20InvalidSender(msg.sender) unless the caller is the
// share owner, the Code4rena H-01 recommendation. Everything else is byte-for-byte
// the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    WERC7575Vault,
    WERC7575ShareToken,
    MiniAsset,
    IShareToken,
    IERC20Errors
} from "../patch/src/test/65495-h-01-missing-authorization-check-allows-unauthorized-fund-wi.sol";

/// Stands in for the Exploit contract's attack step: an arbitrary contract (not the
/// owner) asks the vault to pay the victim's position to the attacker.
contract UnauthorizedCaller {
    function withdrawFor(WERC7575Vault vault, uint256 assets, address receiver, address owner) external {
        vault.withdraw(assets, receiver, owner);
    }

    function redeemFor(WERC7575Vault vault, uint256 shares, address receiver, address owner) external {
        vault.redeem(shares, receiver, owner);
    }
}

// Patch verification for finding 65495 (SukukFi H-01, missing caller/owner check in
// WERC7575Vault.withdraw/redeem). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/65495-h-01-missing-authorization-check-allows-unauthorized-fund-wi_exp.sol.
//
// Run offline: forge test --offline -vv
contract MissingWithdrawAuthPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant VICTIM = 0x000000000000000000000000000000000000a11c;
    uint256 internal constant DEPOSIT = 1000 ether;

    /// The PoC's position: the vault custodies 1000 asset, the victim holds 1000 shares
    /// and has granted the vault standing burn rights.
    function _victimPosition() internal returns (MiniAsset asset, WERC7575ShareToken share, WERC7575Vault vault) {
        asset = new MiniAsset("Underlying", "STOLEN-ASSET");
        share = new WERC7575ShareToken();
        vault = new WERC7575Vault(address(asset), IShareToken(address(share)));
        share.registerVault(address(vault));
        asset.mint(address(vault), DEPOSIT);
        share.mintTo(VICTIM, DEPOSIT);
        share.seedSelfAllowance(VICTIM, type(uint256).max);
    }

    /// Same attack, patched vault: the Exploit's withdraw(DEPOSIT, ATTACKER, victim)
    /// reverts on the owner check, so the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidSender.selector, address(e)));
        e.run();
        assertEq(e.attackerStolen(), 0, "exploit recorded no theft");
        assertEq(e.victimSharesBefore(), 0, "run rolled back entirely");

        // The same call from a non-owner contract against the same position: the victim
        // keeps all shares, the vault keeps custody, the attacker gets nothing.
        (MiniAsset asset, WERC7575ShareToken share, WERC7575Vault vault) = _victimPosition();
        UnauthorizedCaller caller = new UnauthorizedCaller();

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidSender.selector, address(caller)));
        caller.withdrawFor(vault, DEPOSIT, ATTACKER, VICTIM);

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidSender.selector, address(caller)));
        caller.redeemFor(vault, DEPOSIT, ATTACKER, VICTIM);

        assertEq(asset.balanceOf(ATTACKER), 0, "attacker received assets");
        assertEq(share.balanceOf(VICTIM), DEPOSIT, "victim shares burned");
        assertEq(asset.balanceOf(address(vault)), DEPOSIT, "vault lost custody");
    }

    /// The owner can still withdraw its own position, to itself or to another receiver.
    function test_patched_ownerWithdrawStillWorks() public {
        (MiniAsset asset, WERC7575ShareToken share, WERC7575Vault vault) = _victimPosition();
        address receiver = address(0xBEEF);

        vm.prank(VICTIM);
        uint256 burned = vault.withdraw(400 ether, VICTIM, VICTIM);
        assertEq(burned, 400 ether, "shares burned for 400 assets");

        vm.prank(VICTIM);
        vault.withdraw(100 ether, receiver, VICTIM);

        assertEq(asset.balanceOf(VICTIM), 400 ether, "owner received its assets");
        assertEq(asset.balanceOf(receiver), 100 ether, "owner-chosen receiver paid");
        assertEq(share.balanceOf(VICTIM), 500 ether, "owner shares burned 1:1");
        assertEq(asset.balanceOf(address(vault)), 500 ether, "vault keeps the rest");
    }

    /// The owner can still redeem its remaining shares.
    function test_patched_ownerRedeemStillWorks() public {
        (MiniAsset asset, WERC7575ShareToken share, WERC7575Vault vault) = _victimPosition();

        vm.prank(VICTIM);
        uint256 assets = vault.redeem(DEPOSIT, VICTIM, VICTIM);

        assertEq(assets, DEPOSIT, "redeem returns 1:1 assets");
        assertEq(asset.balanceOf(VICTIM), DEPOSIT, "owner received its assets");
        assertEq(share.balanceOf(VICTIM), 0, "owner shares burned");
        assertEq(asset.balanceOf(address(vault)), 0, "vault paid out");
    }
}

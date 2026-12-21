// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: Vault.withdrawAssets subtracts amount once, after the branch.
// The cash branch no longer subtracts as well. Exploit and VaultFixed are unchanged.
import {
    Exploit,
    Asset,
    Vault,
    IERC20,
    InsufficientFunds
} from "../patch/src/test/54895-the-totalft-and-accretingprincipal-are-updated-incorrectly-i.sol";

// Patch verification for finding 54895 (withdrawAssets subtracts a covered withdrawal twice).
// The control (the second subtraction locks the rest) is the PoC's own test,
// test/54895-the-totalft-and-accretingprincipal-are-updated-incorrectly-i_exp.sol.
//
// Run offline, from this folder: forge test --offline -vv
contract Finding54895PatchTest is Test {
    /// Same run, patched vault: after the 50 FT withdrawal totalFt is 150, not 100,
    /// so the run's check reverts and the deposit is not left locked in the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        Vault vault = e.vault();

        vm.expectRevert(bytes("ft"));
        e.run();

        assertEq(asset.balanceOf(address(vault)), 0, "nothing locked in the vault");
        assertEq(asset.balanceOf(address(e)), 0, "depositor received nothing");
        assertEq(vault.totalFt(), 0, "totalFt still 0");
        assertEq(vault.accretingPrincipal(), 0, "principal still 0");
        assertEq(e.locked(), 0, "locked amount not committed");
        assertFalse(e.secondReverted(), "second-revert flag not committed");
    }

    /// An honest deposit can be withdrawn in two steps, and a withdrawal larger than
    /// cash reverts without changing the totals.
    function test_patched_partialWithdrawReturnsTheRest() public {
        Asset asset = new Asset();
        Vault vault = new Vault(IERC20(address(asset)));
        asset.mint(address(this), 200 ether);
        asset.approve(address(vault), type(uint256).max);
        vault.deposit(200 ether);

        vm.expectRevert(abi.encodeWithSelector(InsufficientFunds.selector, 200 ether, 201 ether));
        vault.withdrawAssets(IERC20(address(asset)), address(this), 201 ether);
        assertEq(vault.totalFt(), 200 ether, "short withdraw does not change totalFt");
        assertEq(vault.accretingPrincipal(), 200 ether, "short withdraw does not change principal");
        assertEq(asset.balanceOf(address(vault)), 200 ether, "short withdraw moves no cash");

        uint256 first = vault.withdraw(50 ether);
        uint256 ftAfter = vault.totalFt();
        assertEq(first, 50 ether, "first payout");
        assertEq(asset.balanceOf(address(this)), 50 ether, "user received 50");
        assertEq(asset.balanceOf(address(vault)), 150 ether, "150 cash left");
        assertEq(ftAfter, 150 ether, "totalFt fell by 50");
        assertEq(vault.accretingPrincipal(), 150 ether, "principal fell by 50");

        uint256 rest = vault.withdraw(150 ether);
        assertEq(rest, 150 ether, "rest paid");
        assertEq(asset.balanceOf(address(this)), 200 ether, "user recovered 200");
        assertEq(asset.balanceOf(address(vault)), 0, "vault empty");
        assertEq(vault.totalFt(), 0, "totalFt matches cash");
        assertEq(vault.accretingPrincipal(), 0, "principal matches cash");

        console2.log("patched totalFt after 50");
        console2.log(ftAfter);
        console2.log("patched user balance after full withdraw");
        console2.log(asset.balanceOf(address(this)));
    }
}

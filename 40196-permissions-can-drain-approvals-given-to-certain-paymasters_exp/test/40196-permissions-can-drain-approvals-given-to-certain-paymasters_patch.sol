// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PermissionManager.validateUserOp
// rejects a paymaster that is not in isPaymasterEnabled, and beforeCalls no longer carries
// that check. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/40196-permissions-can-drain-approvals-given-to-certain-paymasters.sol";

// Patch verification for finding 40196 (a permission drains an approval given to a
// non-allowlisted ERC-20 paymaster). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/40196-permissions-can-drain-approvals-given-to-certain-paymasters_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding40196PatchTest is Test {
    /// Same attack, patched PermissionManager: validation rejects the charging paymaster
    /// before EntryPoint calls validatePaymasterUserOp, so no USDC moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken usdc = e.usdc();
        address wallet = address(e.wallet());
        address charger = address(e.charger());
        assertEq(usdc.balanceOf(wallet), 1000e6, "setup: wallet funded");

        vm.expectRevert(abi.encodeWithSelector(DisabledPaymaster.selector, charger));
        e.run();

        // The harm does not happen: the wallet keeps its 1,000 USDC.
        assertEq(usdc.balanceOf(wallet), 1000e6, "wallet keeps its USDC");
        assertEq(usdc.balanceOf(charger), 0, "paymaster got nothing");
        assertEq(e.stolen(), 0, "nothing stolen");
        assertEq(e.profit(), 0, "no profit");

        console.log("patched wallet USDC", usdc.balanceOf(wallet));
        console.log("patched paymaster USDC", usdc.balanceOf(charger));
    }

    /// The permission flow still works: an allowlisted ERC-20 paymaster passes validation,
    /// charges its agreed fee, and the execution phase (beforeCalls) succeeds.
    function test_patched_allowlistedPaymasterStillWorks() public {
        MockToken usdc = new MockToken("USD Coin", "USDC");
        Wallet wallet = new Wallet();
        PermissionManager permissions = new PermissionManager();
        ChargingPaymaster paymaster = new ChargingPaymaster();
        EntryPoint entryPoint = new EntryPoint();

        usdc.mint(address(wallet), 1000e6);
        wallet.approveToken(address(usdc), address(paymaster), 10e6);
        permissions.setPaymasterEnabled(address(paymaster), true);

        Permission memory permission = Permission({account: address(wallet), sessionKey: bytes32(uint256(1))});
        assertEq(permissions.validateUserOp(permission, address(paymaster), address(0)), 0, "validation passes");

        bool executionReverted =
            entryPoint.handleOp(permissions, paymaster, address(wallet), address(usdc), 10e6, permission);

        assertFalse(executionReverted, "beforeCalls succeeds");
        assertEq(usdc.balanceOf(address(wallet)), 990e6, "wallet paid the 10 USDC fee");
        assertEq(usdc.balanceOf(address(paymaster)), 10e6, "paymaster got its fee");

        // Disabling the paymaster again makes validation reject it, before any charge.
        permissions.setPaymasterEnabled(address(paymaster), false);
        vm.expectRevert(abi.encodeWithSelector(DisabledPaymaster.selector, address(paymaster)));
        permissions.validateUserOp(permission, address(paymaster), address(0));

        console.log("honest op: wallet USDC", usdc.balanceOf(address(wallet)));
        console.log("honest op: paymaster fee", usdc.balanceOf(address(paymaster)));
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Magnetar.withdrawToChain
// reverts unless msg.sender == from, the MagnetarV2._checkSender check that H-38
// said was missing. Everything else is the vulnerable file, including Exploit.run().
import "../patch/src/test/27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta.sol";

// Patch verification for finding 27528 (Magnetar has no approval checking).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/27528-h-38-magnetar-contract-has-no-approval-checking-code4rena-ta_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract MagnetarNoApprovalPatchTest is Test {
    uint256 internal constant DEPOSIT = 1000 ether;

    /// Same attack, patched Magnetar: withdrawToChain reverts, so the victim's
    /// 1000 USDO stays in YieldBox and the attacker receives nothing.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        assertEq(exp.yieldBox().balanceOf(address(exp.victim())), DEPOSIT, "setup: victim funded");
        assertEq(exp.token().balanceOf(address(exp)), 0, "setup: attacker empty");

        vm.expectRevert(bytes("MagnetarV2: operator not approved"));
        exp.run();

        assertEq(exp.stolen(), 0, "nothing recorded");
        assertEq(exp.token().balanceOf(address(exp)), 0, "attacker still empty");
        assertEq(exp.yieldBox().balanceOf(address(exp.victim())), DEPOSIT, "victim keeps shares");
        assertEq(exp.token().balanceOf(address(exp.yieldBox())), DEPOSIT, "yieldbox still holds USDO");
        console2.log("victim shares", exp.yieldBox().balanceOf(address(exp.victim())));
        console2.log("attacker tokens", exp.token().balanceOf(address(exp)));
    }

    /// The owner of the shares can still withdraw through Magnetar. A stranger
    /// who passes that owner as `from` cannot.
    function test_patched_ownerWithdrawsOwnShares() public {
        MockERC20 token = new MockERC20();
        MockYieldBox yb = new MockYieldBox(token);
        Magnetar mag = new Magnetar(yb);
        address stranger = address(0xB0B);

        token.mint(address(this), DEPOSIT);
        token.approve(address(yb), DEPOSIT);
        yb.deposit(address(this), address(this), DEPOSIT);
        yb.setApprovalForAll(address(mag), true);
        assertEq(yb.balanceOf(address(this)), DEPOSIT, "owner deposited");

        vm.prank(stranger);
        vm.expectRevert(bytes("MagnetarV2: operator not approved"));
        mag.withdrawToChain(1, address(this), stranger, DEPOSIT, 0);
        assertEq(yb.balanceOf(address(this)), DEPOSIT, "stranger moved nothing");
        assertEq(token.balanceOf(stranger), 0, "stranger received nothing");

        mag.withdrawToChain(1, address(this), address(this), DEPOSIT, 0);
        assertEq(yb.balanceOf(address(this)), 0, "shares withdrawn");
        assertEq(token.balanceOf(address(this)), DEPOSIT, "owner received USDO");
        console2.log("owner tokens", token.balanceOf(address(this)));
    }
}

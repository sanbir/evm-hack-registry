// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched Payment: payWithERC20 is internal (crestal-omni-contracts PR 16,
// commit 37ed043). The Exploit still sends the pre-fix selector through IPaymentV1.
import "../patch/src/test/55092-h-1-anyone-who-is-approving-blueprintv5-contract-to-spend-er.sol";

/// Blueprint-style child. Its own code calls the internal payer, and the payer
/// is the caller, which is how a normal payment names `from`.
contract HonestBlueprint is Payment {
    function pay(address token, uint256 amount, address to) external {
        payWithERC20(token, amount, msg.sender, to);
    }
}

// Patch verification for Sherlock H-1 (public payWithERC20).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test_exploit_public_pay_drains_approval.
//
// Run offline: forge test --offline -vv
contract PaymentPayWithERC20PatchTest is Test {
    /// Same attack, patched Payment: the payWithERC20 call hits no function and
    /// reverts, so the victim's 1000 USDC and the allowance stay where they are.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockUSDC usdc = e.usdc();
        address victim = address(e.victim());
        address blueprint = address(e.blueprint());

        assertEq(usdc.balanceOf(victim), 1000 ether, "setup: victim funded");
        assertEq(usdc.allowance(victim, blueprint), 1000 ether, "setup: allowance");
        assertEq(usdc.balanceOf(address(e)), 0, "setup: attacker empty");

        vm.expectRevert(bytes(""));
        e.run();

        assertEq(usdc.balanceOf(victim), 1000 ether, "victim intact");
        assertEq(usdc.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(usdc.allowance(victim, blueprint), 1000 ether, "allowance intact");
        console2.log("victim USDC after blocked attack", usdc.balanceOf(victim));
        console2.log("attacker USDC after blocked attack", usdc.balanceOf(address(e)));
    }

    /// A user paying through a child contract still moves only their own tokens,
    /// and an outside caller of the old selector cannot spend the leftover allowance.
    function test_patched_honestPaymentStillWorks() public {
        HonestBlueprint pay = new HonestBlueprint();
        MockUSDC usdc = new MockUSDC();
        address user = address(0xA11CE);
        address recipient = address(0xB0B);
        address attacker = address(0xBAD);

        usdc.mint(user, 1000 ether);
        vm.prank(user);
        usdc.approve(address(pay), 1000 ether);

        vm.prank(user);
        vm.expectRevert(bytes("token not enabled"));
        pay.pay(address(usdc), 250 ether, recipient);
        assertEq(usdc.balanceOf(user), 1000 ether, "disabled token moves nothing");

        pay.addPaymentAddress(address(usdc));

        vm.prank(user);
        vm.expectRevert(bytes("Cannot transfer to self address"));
        pay.pay(address(usdc), 1 ether, user);

        vm.prank(user);
        vm.expectRevert(bytes("Invalid to address"));
        pay.pay(address(usdc), 1 ether, address(0));

        vm.prank(user);
        vm.expectRevert(bytes("Amount must be greater than 0"));
        pay.pay(address(usdc), 0, recipient);

        vm.prank(user);
        pay.pay(address(usdc), 250 ether, recipient);
        assertEq(usdc.balanceOf(user), 750 ether, "user paid 250");
        assertEq(usdc.balanceOf(recipient), 250 ether, "recipient received 250");
        assertEq(usdc.allowance(user, address(pay)), 750 ether, "allowance reduced by 250");

        vm.prank(attacker);
        (bool ok, bytes memory ret) = address(pay).call(
            abi.encodeWithSignature(
                "payWithERC20(address,uint256,address,address)", address(usdc), 750 ether, user, attacker
            )
        );
        assertFalse(ok, "old public selector is gone");
        assertEq(ret.length, 0, "empty revert data");
        assertEq(usdc.balanceOf(user), 750 ether, "leftover balance stays");
        assertEq(usdc.balanceOf(attacker), 0, "attacker received nothing");
        assertEq(usdc.allowance(user, address(pay)), 750 ether, "leftover allowance stays");
        console2.log("user USDC after honest payment", usdc.balanceOf(user));
        console2.log("recipient USDC after honest payment", usdc.balanceOf(recipient));
    }
}

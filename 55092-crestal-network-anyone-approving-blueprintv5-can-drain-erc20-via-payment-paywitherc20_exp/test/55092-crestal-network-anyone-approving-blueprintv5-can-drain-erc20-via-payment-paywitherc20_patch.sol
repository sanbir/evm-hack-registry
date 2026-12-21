// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): payWithERC20 is internal,
// the change Crestal shipped in crestal-omni-contracts#16. The Exploit sends the same
// calldata as before (it reaches the old selector through IPaymentV1, because the
// patched contract no longer has it).
import "../patch/src/test/55092-crestal-network-anyone-approving-blueprintv5-can-drain-erc20-via-payment-paywitherc20.sol";

/// Blueprint's pattern: a contract that inherits Payment calls the now-internal
/// pull and sends an approved user's tokens to the fee wallet.
contract HonestBlueprint is Payment {
    address public immutable feeCollectionWallet;

    constructor(address feeWallet) {
        feeCollectionWallet = feeWallet;
    }

    function payForCreateAgent(address token, uint256 cost, address user) external {
        payWithERC20(token, cost, user, feeCollectionWallet);
    }
}

// Patch verification for finding 55092 (Payment.payWithERC20 is public).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/55092-crestal-network-anyone-approving-blueprintv5-can-drain-erc20-via-payment-paywitherc20_exp.sol.
//
// Run offline: forge test --offline -vv
contract PayWithERC20PatchTest is Test {
    /// Same attack, patched Payment: the payWithERC20 call hits no function and
    /// reverts, so the attacker receives nothing.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockUSDC usdc = exploit.usdc();
        address victim = address(exploit.victim());
        assertEq(usdc.balanceOf(victim), 0, "setup: victim unfunded until run()");
        assertEq(usdc.allowance(victim, address(exploit.payment())), type(uint256).max, "setup: victim approved Payment");

        vm.expectRevert(bytes(""));
        exploit.run();

        assertEq(usdc.balanceOf(victim), 0, "mint rolled back; victim still empty");
        assertEq(usdc.balanceOf(address(exploit)), 0, "attacker received nothing");
        assertEq(exploit.profit(), 0, "no profit recorded");
        assertEq(exploit.victimBefore(), 0, "run() reverted before recording a drain");
        assertEq(exploit.victimAfter(), 0, "run() reverted before recording a drain");
        assertEq(usdc.allowance(victim, address(exploit.payment())), type(uint256).max, "allowance unchanged");

        emit log_named_uint("victim USDC after reverted run", usdc.balanceOf(victim));
        emit log_named_uint("attacker USDC", usdc.balanceOf(address(exploit)));
        emit log_named_uint("recorded profit", exploit.profit());
    }

    /// Code that inherits Payment can still pull an approved user's tokens to the
    /// fee wallet. An outside caller cannot use the old public selector to take the rest.
    function test_patched_blueprintPaymentStillWorks() public {
        MockUSDC usdc = new MockUSDC();
        address feeWallet = address(0xFEE);
        HonestBlueprint blueprint = new HonestBlueprint(feeWallet);
        address user = address(0xA11CE);
        uint256 cost = 100e6;

        usdc.mint(user, 10_000e6);
        vm.prank(user);
        usdc.approve(address(blueprint), type(uint256).max);

        blueprint.payForCreateAgent(address(usdc), cost, user);
        assertEq(usdc.balanceOf(user), 10_000e6 - cost, "user paid the create-agent cost");
        assertEq(usdc.balanceOf(feeWallet), cost, "fee wallet received the cost");
        assertEq(usdc.allowance(user, address(blueprint)), type(uint256).max, "max allowance unchanged");
        emit log_named_uint("user USDC after payment", usdc.balanceOf(user));
        emit log_named_uint("fee wallet USDC", usdc.balanceOf(feeWallet));

        address attacker = address(0xB0B);
        vm.prank(attacker);
        (bool ok, bytes memory ret) = address(blueprint).call(
            abi.encodeWithSignature(
                "payWithERC20(address,uint256,address,address)",
                address(usdc),
                10_000e6 - cost,
                user,
                attacker
            )
        );
        assertFalse(ok, "old public selector is gone");
        assertEq(ret.length, 0, "empty revert data");
        assertEq(usdc.balanceOf(user), 10_000e6 - cost, "remainder stays with the user");
        assertEq(usdc.balanceOf(attacker), 0, "attacker received nothing");
        assertEq(usdc.balanceOf(feeWallet), cost, "fee wallet unchanged");

        vm.expectRevert(bytes("Cannot transfer to self address"));
        blueprint.payForCreateAgent(address(usdc), cost, feeWallet);

        vm.expectRevert(bytes("Amount must be greater than 0"));
        blueprint.payForCreateAgent(address(usdc), 0, user);

        HonestBlueprint toZero = new HonestBlueprint(address(0));
        vm.expectRevert(bytes("Invalid to address"));
        toZero.payForCreateAgent(address(usdc), cost, user);
    }
}

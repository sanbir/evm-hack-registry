// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): XChainController keeps a per-chain
// sent mark for the current rebalance. pushVaultAmounts rejects a chain that was already pushed,
// and receiveAllocationsFromGameGuard (the start of a rebalance) clears the marks. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/12294-h-12-attacker-can-prevent-the-system-from-entering-step-5-du.sol";

// Patch verification for finding 12294 (a second pushVaultAmounts blocks Derby rebalance step 5).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/12294-h-12-attacker-can-prevent-the-system-from-entering-step-5-du_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding12294PatchTest is Test {
    uint256 constant DEPOSIT = 12_000e6;

    /// Same attack, patched controller: the second push of chain 2 reverts, so fundsReceived
    /// stays 3 and step 5 moves the 12,000 USDC to the chain 2 vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        XChainController controller = e.controller();
        Token token = e.token();
        address vault2 = e.VAULT2();

        // The PoC's own run() reverts at its second push of chain 2.
        vm.expectRevert(bytes("xChainController: chain already pushed"));
        e.run();

        // Replay the same steps on the same deployment, step by step.
        token.mint(address(controller), DEPOSIT);
        controller.pushVaultAmounts(1, 1);
        controller.pushVaultAmounts(1, 2);
        controller.pushVaultAmounts(1, 3);
        e.xprovider().reportFunds(controller, 1);
        assertEq(controller.fundsReceived(1), 3, "ready for step 5");
        assertEq(controller.getAmountToDeposit(1, 2), DEPOSIT, "chain 2 deposit queued");

        // The attacker's extra push of chain 2 is rejected and does not count.
        vm.prank(address(0xBAD));
        vm.expectRevert(bytes("xChainController: chain already pushed"));
        controller.pushVaultAmounts(1, 2);
        assertEq(controller.fundsReceived(1), 3, "fundsReceived not over-counted");
        assertEq(controller.activeVaults(1), 3, "activeVaults");

        // Step 5 is entered and the deposit leaves the controller.
        controller.sendFundsToVault(1, 0, 2, 0);
        assertEq(token.balanceOf(vault2), DEPOSIT, "chain 2 vault received 12,000 USDC");
        assertEq(token.balanceOf(address(controller)), 0, "nothing stuck in the controller");
        assertEq(controller.getAmountToDeposit(1, 2), 0, "deposit cleared");

        console2.log("fundsReceived after rejected push", controller.fundsReceived(1));
        console2.log("chain 2 vault USDC", token.balanceOf(vault2));
        console2.log("controller USDC", token.balanceOf(address(controller)));
    }

    /// A full honest rebalance still works on the patched controller (every chain pushed once,
    /// step 5 for every chain), and the next rebalance can push every chain again because
    /// receiveAllocationsFromGameGuard clears the sent marks.
    function test_patched_rebalanceAndNextRebalanceStillWork() public {
        Token token = new Token();
        XProvider xprovider = new XProvider();
        XChainController controller = new XChainController(address(this), address(this));
        controller.setHomeXProvider(address(xprovider));
        uint32[] memory ids = new uint32[](3);
        ids[0] = 1;
        ids[1] = 2;
        ids[2] = 3;
        controller.setChainIds(ids);
        address v1 = address(uint160(0xA11));
        address v2 = address(uint160(0xB22));
        address v3 = address(uint160(0xC33));
        controller.setVaultChainAddress(1, 1, v1, address(token));
        controller.setVaultChainAddress(1, 2, v2, address(token));
        controller.setVaultChainAddress(1, 3, v3, address(token));

        // Rebalance 1: allocations 30/30/20 on 50,000 / 18,000 / 12,000 USDC.
        int256[] memory deltas = new int256[](3);
        deltas[0] = 30;
        deltas[1] = 30;
        deltas[2] = 20;
        controller.receiveAllocationsFromGameGuard(1, deltas);
        controller.setTotalUnderlyingGuard(1, 1, 50_000e6, 50_000e6, 0);
        controller.setTotalUnderlyingGuard(1, 2, 18_000e6, 18_000e6, 0);
        controller.setTotalUnderlyingGuard(1, 3, 12_000e6, 12_000e6, 0);

        controller.pushVaultAmounts(1, 1);
        controller.pushVaultAmounts(1, 2);
        controller.pushVaultAmounts(1, 3);
        assertEq(controller.getAmountToDeposit(1, 2), 12_000e6, "chain 2 deposit");
        assertEq(controller.getAmountToDeposit(1, 3), 8_000e6, "chain 3 deposit");
        // Chain 1's 20,000 USDC withdrawal arrives at the controller and is reported.
        token.mint(address(controller), 20_000e6);
        xprovider.reportFunds(controller, 1);
        assertEq(controller.fundsReceived(1), 3, "fundsReceived == activeVaults");

        controller.sendFundsToVault(1, 0, 1, 0);
        controller.sendFundsToVault(1, 0, 2, 0);
        controller.sendFundsToVault(1, 0, 3, 0);
        assertEq(token.balanceOf(v2), 12_000e6, "chain 2 vault funded");
        assertEq(token.balanceOf(v3), 8_000e6, "chain 3 vault funded");
        assertEq(token.balanceOf(address(controller)), 0, "controller forwarded everything");

        // Rebalance 2: same allocations, new underlyings 40,000 / 24,000 / 16,000 USDC.
        int256[] memory zero = new int256[](3);
        controller.receiveAllocationsFromGameGuard(1, zero);
        controller.setTotalUnderlyingGuard(1, 1, 40_000e6, 40_000e6, 0);
        controller.setTotalUnderlyingGuard(1, 2, 24_000e6, 24_000e6, 0);
        controller.setTotalUnderlyingGuard(1, 3, 16_000e6, 16_000e6, 0);
        uint256 before = controller.fundsReceived(1);

        controller.pushVaultAmounts(1, 1);
        controller.pushVaultAmounts(1, 2);
        controller.pushVaultAmounts(1, 3);
        assertEq(controller.getAmountToDeposit(1, 2), 6_000e6, "rebalance 2: chain 2 deposit");
        assertEq(controller.getAmountToDeposit(1, 3), 4_000e6, "rebalance 2: chain 3 deposit");
        assertEq(controller.fundsReceived(1), before + 2, "two deposit chains counted once each");

        // Within rebalance 2, a repeat push is rejected again.
        vm.expectRevert(bytes("xChainController: chain already pushed"));
        controller.pushVaultAmounts(1, 2);
        assertEq(controller.fundsReceived(1), before + 2, "repeat push not counted");
    }
}

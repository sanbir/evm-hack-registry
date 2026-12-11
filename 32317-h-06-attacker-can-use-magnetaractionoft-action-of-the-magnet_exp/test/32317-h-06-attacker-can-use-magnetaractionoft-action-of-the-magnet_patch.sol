// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Magnetar.burst() no longer has the
// OFT action (Tapioca's fix, tapioca-periph commit d4bb69d), so an OFT action reverts with
// Magnetar_ActionNotValid; the reduced asset-module path checks the burst caller with
// _checkSender, as the real MagnetarAssetModule does under delegatecall. Everything else,
// including the Exploit and the attack it runs, is the vulnerable file unchanged.
import "../patch/src/test/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet.sol";

// Patch verification for finding 32317 (Tapioca H-06, Magnetar OFT self-call).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/32317-h-06-attacker-can-use-magnetaractionoft-action-of-the-magnet_exp.sol.
//
// Run offline: forge test --offline -vv
contract MagnetarOftSelfCallPatchTest is Test {
    /// Same attack, patched Magnetar: the outer OFT action is rejected, so Magnetar never
    /// calls itself and the victim's collateral stays where it is.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Market market = exp.market();
        MockERC20 token = exp.token();
        assertEq(market.collateral(exp.VICTIM()), 100 ether, "setup: victim collateral");

        vm.expectRevert(bytes("Magnetar_ActionNotValid"));
        exp.run();

        assertEq(market.collateral(exp.VICTIM()), 100 ether, "victim keeps collateral");
        assertEq(token.balanceOf(address(market)), 100 ether, "market keeps the tokens");
        assertEq(token.balanceOf(exp.ATTACKER()), 0, "attacker got nothing");
    }

    /// The asset-module action without the OFT wrapper cannot act for another user either:
    /// _checkSender now sees the burst caller, not Magnetar.
    function test_patched_assetModuleForOtherUserReverts() public {
        Exploit exp = new Exploit();
        Magnetar magnetar = exp.magnetar();
        address stranger = address(0xBEEF);

        MagnetarCall[] memory actions = new MagnetarCall[](1);
        actions[0] = MagnetarCall({
            id: MagnetarAction.AssetModule,
            target: address(0),
            value: 0,
            call: abi.encode(exp.VICTIM(), stranger, exp.COLLATERAL())
        });

        vm.prank(stranger);
        vm.expectRevert(bytes("Magnetar_NotAuthorized"));
        magnetar.burst(actions);

        assertEq(exp.market().collateral(exp.VICTIM()), 100 ether, "victim keeps collateral");
        assertEq(exp.token().balanceOf(stranger), 0, "stranger got nothing");
    }

    /// Honest use still works: the user withdraws part of their own collateral through burst().
    function test_patched_userWithdrawsOwnCollateral() public {
        Exploit exp = new Exploit();
        Magnetar magnetar = exp.magnetar();
        address user = exp.VICTIM();

        MagnetarCall[] memory actions = new MagnetarCall[](1);
        actions[0] = MagnetarCall({
            id: MagnetarAction.AssetModule,
            target: address(0),
            value: 0,
            call: abi.encode(user, user, 40 ether)
        });

        vm.prank(user);
        magnetar.burst(actions);

        assertEq(exp.market().collateral(user), 60 ether, "collateral reduced by 40");
        assertEq(exp.token().balanceOf(user), 40 ether, "user received 40");
    }
}

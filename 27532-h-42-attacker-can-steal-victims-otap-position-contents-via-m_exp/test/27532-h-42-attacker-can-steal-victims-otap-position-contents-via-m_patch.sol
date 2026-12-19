// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched MagnetarMarketModule: exitPositionAndRemoveCollateral requires user == msg.sender
// (Code4rena 2023-07 Tapioca H-42). The exploit and the rest of the file are unchanged.
import "../patch/src/test/27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m.sol";

// The control (the attack succeeds on the original code) is
// test/27532-h-42-attacker-can-steal-victims-otap-position-contents-via-m_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract StealOtapPatchTest is Test {
    /// Same two-step attack. The first call passes the victim, so the patched module
    /// reverts and the locked shares never move.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        assertEq(exp.otap().ownerOf(exp.OTAP_ID()), address(exp.victim()), "setup: victim owns oTAP");
        assertEq(exp.tolp().lockedShares(exp.TOLP_ID()), exp.SHARES(), "setup: shares locked");
        assertEq(exp.shareToken().balanceOf(address(exp)), 0, "setup: attacker has no shares");

        vm.expectRevert(bytes("Magnetar: not authorized"));
        exp.run();

        assertEq(exp.shareToken().balanceOf(address(exp)), 0, "attacker received nothing");
        assertEq(exp.shareToken().balanceOf(address(exp.victim())), 0, "victim was not paid by a partial unlock");
        assertEq(exp.tolp().lockedShares(exp.TOLP_ID()), exp.SHARES(), "shares still locked");
        assertEq(exp.otap().ownerOf(exp.OTAP_ID()), address(exp.victim()), "oTAP stays with victim");
        assertEq(exp.stolen(), 0, "stolen counter unset");
    }

    /// The owner can still exit their oTAP and unlock the tOLP to themselves in one call.
    function test_patched_ownerExitUnlocksSharesToSelf() public {
        Exploit exp = new Exploit();
        MagnetarMarketModule mag = exp.magnetar();
        address victim = address(exp.victim());
        OTAP otap = exp.otap();
        address broker = address(exp.broker());
        address tolp = address(exp.tolp());

        MagnetarMarketModule.RemoveAndRepay memory data = MagnetarMarketModule.RemoveAndRepay({
            exitData: MagnetarMarketModule.ExitData({
                exit: true,
                target: broker,
                oTAPTokenID: exp.OTAP_ID()
            }),
            unlockData: MagnetarMarketModule.UnlockData({
                unlock: true,
                target: tolp,
                tokenId: exp.TOLP_ID()
            })
        });

        vm.prank(victim);
        mag.exitPositionAndRemoveCollateral(victim, data, otap);

        assertEq(exp.shareToken().balanceOf(address(exp.victim())), exp.SHARES(), "owner received locked shares");
        assertEq(exp.shareToken().balanceOf(address(exp)), 0, "attacker received nothing");
        assertEq(exp.tolp().lockedShares(exp.TOLP_ID()), 0, "position unlocked");
        assertEq(exp.otap().ownerOf(exp.OTAP_ID()), address(0), "oTAP consumed");
    }
}

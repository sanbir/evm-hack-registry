// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): the gateway passes
// balanceOf(msg.sender) into LockingController.increaseUnwindingEpochs, and the
// controller burns that amount. infiniFi shipped this in 708f8bf. The Exploit
// and the call it makes are unchanged.
import "../patch/src/test/55052-referencing-the-gateway-balance-in-lockingcontrollerincrease.sol";

// Patch verification for finding 55052 (gateway balance in increaseUnwindingEpochs).
// The control (the call is DoSed on the original code) is the PoC's own test,
// test/55052-referencing-the-gateway-balance-in-lockingcontrollerincrease_exp.sol.
//
// Run offline, from this folder: forge test --offline -vv
contract Finding55052PatchTest is Test {
    /// Same run, patched controller: the caller holds 0 shares, so the burn amount
    /// is 0. The call does not revert, and the exploit's DoS require fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LockedPositionToken liusd = e.liusd10();
        Gateway gateway = e.gateway();

        vm.expectRevert(bytes("harm not demonstrated: alice should be DoSed"));
        e.run();

        // The run was rolled back: nothing was minted, and the gateway holds no dust.
        assertEq(liusd.balanceOf(address(gateway)), 0, "gateway empty after rollback");
        assertEq(liusd.totalSupply(), 0, "no shares left outstanding");
        assertEq(e.controller().shares(address(e.alice()), 12), 0, "no epoch-12 shares booked");
        console2.log("patched run reverted; gateway balance", liusd.balanceOf(address(gateway)));
    }

    /// A caller who holds shares can extend them while someone else's tokens sit
    /// on the gateway. A caller who holds none does not move that dust.
    function test_patched_callerSharesMoveDespiteDust() public {
        LockingController controller = new LockingController();
        Gateway gateway = new Gateway(controller);
        controller.setGateway(address(gateway));
        User alice = new User();
        User bob = new User();

        controller.createPosition(address(alice), 1000, 10);
        controller.createPosition(address(bob), 1000, 10);
        LockedPositionToken liusd10 = controller.shareToken(10);
        LockedPositionToken liusd12 = controller.shareToken(12);

        bob.transferToken(liusd10, address(gateway), 1000);
        assertEq(liusd10.balanceOf(address(gateway)), 1000, "bob dust on gateway");

        // This contract holds no shares. The call must succeed and leave the dust.
        gateway.increaseUnwindingEpochs(10, 12);
        assertEq(liusd10.balanceOf(address(gateway)), 1000, "zero-share call leaves dust");
        assertEq(liusd12.balanceOf(address(this)), 0, "zero-share call mints nothing");

        alice.approveToken(liusd10, address(gateway), 1000);
        vm.prank(address(alice));
        gateway.increaseUnwindingEpochs(10, 12);

        assertEq(liusd10.balanceOf(address(alice)), 0, "alice epoch-10 tokens burned");
        assertEq(liusd12.balanceOf(address(alice)), 1000, "alice received epoch-12 tokens");
        assertEq(liusd10.balanceOf(address(gateway)), 1000, "bob dust still on gateway");
        assertEq(liusd12.balanceOf(address(gateway)), 0, "new tokens returned to alice");
        assertEq(liusd10.totalSupply(), 1000, "only bob's epoch-10 tokens remain");
        console2.log("alice epoch-12", liusd12.balanceOf(address(alice)));
        console2.log("gateway epoch-10 dust", liusd10.balanceOf(address(gateway)));
    }
}

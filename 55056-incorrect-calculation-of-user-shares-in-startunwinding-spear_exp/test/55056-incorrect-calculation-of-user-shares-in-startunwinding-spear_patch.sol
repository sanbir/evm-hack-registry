// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// Patched copy: startUnwinding credits `_shares`, not share.balanceOf(gateway).
// The Exploit and its run() are otherwise the original file. The control is
// test/55056-incorrect-calculation-of-user-shares-in-startunwinding-spear_exp.sol.
import "../patch/src/test/55056-incorrect-calculation-of-user-shares-in-startunwinding-spear.sol";

contract Finding55056PatchTest is Test {
    uint256 internal constant UNIT = 1000e6;

    /// Same run() against the patched controller. The credit is 1000e6, so the
    /// run's require that it equal 2000e6 reverts and every mint is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("bob credit"));
        e.run();

        assertEq(e.receipt().balanceOf(address(e.bob())), 0, "bob receipt");
        assertEq(e.share().balanceOf(address(e.alice())), 0, "alice shares");
        assertEq(e.share().balanceOf(address(e.gateway())), 0, "gateway shares");
        assertEq(e.share().totalSupply(), 0, "no shares left minted");
        assertEq(e.controller().totalReceiptTokens(), 0, "bucket");
        assertEq(e.controller().credit(address(e.bob())), 0, "bob credit");
        assertEq(e.receipt().balanceOf(address(e.alice())), 0, "alice receipt");
        assertFalse(e.aliceReverted(), "flag");
        console2.log("patched run reverted; bob receipt");
        console2.log(e.receipt().balanceOf(address(e.bob())));
    }

    /// Residual shares on the gateway no longer change the credit. Each of
    /// Alice, Bob, and Carol unwinds 1000e6 and receives 1000e6.
    function test_patched_unwindCreditsOnlyTheSharesArgument() public {
        Exploit e = new Exploit();
        ERC20 share = e.share();
        ERC20 receipt = e.receipt();
        LockingController controller = e.controller();
        Gateway gateway = e.gateway();
        User alice = e.alice();
        User bob = e.bob();
        User carol = e.carol();

        share.mint(address(alice), UNIT);
        share.mint(address(bob), UNIT);
        share.mint(address(carol), UNIT);
        receipt.mint(address(controller), UNIT * 3);
        controller.fund(UNIT * 3);

        alice.gift(share, address(gateway));
        assertEq(share.balanceOf(address(gateway)), UNIT, "residual on gateway");

        bob.unwind(gateway, share);
        assertEq(controller.credit(address(bob)), UNIT, "bob credit");
        assertEq(receipt.balanceOf(address(bob)), UNIT, "bob receipt");
        assertEq(controller.totalReceiptTokens(), UNIT * 2, "bucket after bob");
        assertEq(share.balanceOf(address(gateway)), UNIT, "alice shares remain");
        assertEq(share.totalSupply(), UNIT * 2, "bob shares burned");

        carol.unwind(gateway, share);
        assertEq(controller.credit(address(carol)), UNIT, "carol credit");
        assertEq(receipt.balanceOf(address(carol)), UNIT, "carol receipt");
        assertEq(controller.totalReceiptTokens(), UNIT, "bucket after carol");

        gateway.rescue(address(alice));
        assertEq(share.balanceOf(address(alice)), UNIT, "rescued");
        alice.unwind(gateway, share);
        assertEq(controller.credit(address(alice)), UNIT, "alice credit");
        assertEq(receipt.balanceOf(address(alice)), UNIT, "alice receipt");
        assertEq(controller.totalReceiptTokens(), 0, "bucket empty");
        assertEq(share.balanceOf(address(alice)), 0, "alice shares burned");
        assertEq(share.balanceOf(address(gateway)), 0, "gateway clear");
        assertEq(receipt.balanceOf(address(bob)), UNIT, "bob still 1000");

        console2.log("patched bob credit");
        console2.log(controller.credit(address(bob)));
        console2.log("patched alice receipt");
        console2.log(receipt.balanceOf(address(alice)));
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): SubnetActor.leave() refunds the
// leaver's genesisBalance with supplySource.transferFunds (the ERC20 supply token) instead of
// collateralSource.transferFunds (native ETH), the change upstream IPC shipped in
// consensus-shipyard/ipc#1336. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the attack it runs.
import "../patch/src/test/65092-h-05-incorrect-supply-fund-transferral-in-function-leave-can.sol";

// Patch verification for finding 65092 (Recall H-05, leave() refunds genesis in the wrong asset).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65092-h-05-incorrect-supply-fund-transferral-in-function-leave-can_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding65092PatchTest is Test {
    /// Same run, patched actor: leave() hands back the 10 SUP the attacker pre-funded, not
    /// 10 ETH of other validators' collateral, so the exploit's "stolen ETH" check fails
    /// and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        SubnetActor actor = e.actor();
        MockERC20 supply = e.supply();
        Attacker attacker = e.attacker();

        vm.expectRevert(bytes("stolen ETH"));
        e.run{value: 100 ether}();

        assertEq(address(actor).balance, 0, "rolled back: no collateral moved");
        assertEq(address(attacker).balance, 0, "rolled back: attacker holds no ETH");
        assertEq(supply.balanceOf(address(actor)), 0, "rolled back: no SUP locked");

        // The same steps without the exploit's final check: 20 ETH of other validators'
        // collateral in the actor, the attacker pre-funds 10 SUP, joins with 1 wei, leaves.
        (bool ok,) = address(actor).call{value: 20 ether}("");
        assertTrue(ok, "fund actor");
        supply.mint(address(attacker), 10 ether);
        vm.deal(address(attacker), 1);

        attacker.attack(10 ether, 1);

        // Harm absent: the attacker gets its own 10 SUP and its 1 wei stake back, nothing more.
        assertEq(address(attacker).balance, 1, "only the 1 wei stake comes back");
        assertEq(supply.balanceOf(address(attacker)), 10 ether, "genesis refunded in SUP");
        assertEq(supply.balanceOf(address(actor)), 0, "no SUP stuck in the actor");
        assertEq(address(actor).balance, 20 ether, "other validators' collateral intact");
        assertEq(actor.genesisBalance(address(attacker)), 0, "genesis balance cleared");
        assertEq(actor.genesisCircSupply(), 0, "genesis supply cleared");
        console2.log("actor ETH after patched leave", address(actor).balance);
        console2.log("attacker SUP after patched leave", supply.balanceOf(address(attacker)));
    }

    /// Honest validators can still pre-fund, join and leave before bootstrap: each gets back
    /// exactly the SUP and the ETH it put in, and the other validator's collateral is untouched.
    function test_patched_leaveRefundsGenesisAndCollateral() public {
        MockERC20 supply = new MockERC20();
        SubnetActor actor = new SubnetActor(address(supply));
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        supply.mint(alice, 5 ether);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 3 ether);

        vm.startPrank(alice);
        supply.approve(address(actor), 5 ether);
        actor.preFund(5 ether);
        actor.join{value: 2 ether}();
        vm.stopPrank();
        vm.prank(bob);
        actor.join{value: 3 ether}();

        assertEq(supply.balanceOf(address(actor)), 5 ether, "SUP locked");
        assertEq(address(actor).balance, 5 ether, "ETH collateral locked");

        vm.prank(alice);
        actor.leave();
        assertEq(supply.balanceOf(alice), 5 ether, "alice: genesis back in SUP");
        assertEq(alice.balance, 2 ether, "alice: collateral back in ETH");
        assertEq(supply.balanceOf(address(actor)), 0, "no SUP left");
        assertEq(address(actor).balance, 3 ether, "bob's collateral untouched");
        assertEq(actor.totalCollateral(), 3 ether, "total collateral");
        assertEq(actor.genesisCircSupply(), 0, "genesis supply");

        // A validator with no genesis balance leaves with its collateral only.
        vm.prank(bob);
        actor.leave();
        assertEq(bob.balance, 3 ether, "bob: collateral back");
        assertEq(supply.balanceOf(bob), 0, "bob: no SUP");
        assertEq(address(actor).balance, 0, "actor empty");
        assertEq(actor.totalCollateral(), 0, "no collateral left");
    }
}

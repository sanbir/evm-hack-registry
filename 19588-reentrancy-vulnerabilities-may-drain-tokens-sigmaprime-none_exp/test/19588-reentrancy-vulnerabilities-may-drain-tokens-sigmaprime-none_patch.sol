// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FuroVesting.stopVesting
// deletes vests[vestId] before either _transferToken, the reorder sushiswap/furo#17
// shipped. Everything else is the vulnerable file, including the Exploit and run().
import "../patch/src/test/19588-reentrancy-vulnerabilities-may-drain-tokens-sigmaprime-none.sol";

// Patch verification for finding 19588 (stopVesting reenters before delete).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/19588-reentrancy-vulnerabilities-may-drain-tokens-sigmaprime-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding19588PatchTest is Test {
    /// Same attack, patched vesting: run() pays once, so its require(balance == 200) reverts
    /// and the credit, the payment and the callback are rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        uint256 balBefore = e.token().balanceOf(address(e));
        uint256 boxBefore = e.bento().balanceOf(address(e.token()), address(e.vesting()));
        assertEq(balBefore, 0, "setup: attacker holds nothing");
        assertEq(boxBefore, 0, "setup: box holds nothing");

        vm.expectRevert(bytes("drained"));
        e.run();

        assertEq(e.token().balanceOf(address(e)), balBefore, "attacker balance unchanged");
        assertEq(e.bento().balanceOf(address(e.token()), address(e.vesting())), boxBefore, "box unchanged");
        assertEq(e.reentries(), 0, "reverted callback left no reentry count");
        console2.log("patched run reverted; attacker balance", e.token().balanceOf(address(e)));
        console2.log("patched run reverted; box shares", e.bento().balanceOf(address(e.token()), address(e.vesting())));
    }

    /// An honest stop still pays the vested 100 once. The token callback re-enters and
    /// hits NotOwner; the other 100 shares stay in the box.
    function test_patched_stopVestingPaysTheVestOnce() public {
        CallbackToken token = new CallbackToken();
        MockBento bento = new MockBento();
        ReenteringOwner owner = new ReenteringOwner();
        vm.warp(1);
        owner.go(bento, token);

        assertTrue(owner.tried(), "callback reentered");
        assertTrue(owner.innerNotOwner(), "reentered stopVesting hit NotOwner");
        assertEq(token.balanceOf(address(owner)), 100, "owner paid once");
        assertEq(bento.balanceOf(address(token), address(owner.vesting())), 100, "other 100 stays");
        FuroVesting vesting = owner.vesting();
        (address vestOwner,,,,,,,,) = vesting.vests(1);
        assertEq(vestOwner, address(0), "vest row cleared");

        vm.expectRevert(FuroVesting.NotOwner.selector);
        vesting.stopVesting(1, false);

        console2.log("honest stop paid", token.balanceOf(address(owner)));
        console2.log("box shares left", bento.balanceOf(address(token), address(owner.vesting())));
    }

    /// A partly vested stop pays the unlocked step to the recipient and the remainder
    /// back to the owner. Shares above this vest stay in the box.
    function test_patched_stopVestingReturnsUnvestedRemainder() public {
        CallbackToken token = new CallbackToken();
        MockBento bento = new MockBento();
        FuroVesting vesting = new FuroVesting(bento);
        address recipient = address(0xBEEF);
        bento.credit(address(token), address(vesting), 250);
        vm.warp(1);
        // steps=2, stepAmount=100, one step passed: canClaim=100, returnAmount=100.
        vesting.seed(1, address(this), recipient, address(token), 0, 100, 2);

        vm.expectRevert(FuroVesting.NotOwner.selector);
        vm.prank(address(0xB0B));
        vesting.stopVesting(1, false);

        vesting.stopVesting(1, false);
        assertEq(token.balanceOf(recipient), 100, "recipient gets the vested step");
        assertEq(token.balanceOf(address(this)), 100, "owner gets the unvested step back");
        assertEq(bento.balanceOf(address(token), address(vesting)), 50, "surplus stays in the box");
        (address vestOwner,,,,,,,,) = vesting.vests(1);
        assertEq(vestOwner, address(0), "vest row cleared");
        console2.log("recipient", token.balanceOf(recipient));
        console2.log("owner refund", token.balanceOf(address(this)));
        console2.log("surplus left", bento.balanceOf(address(token), address(vesting)));
    }
}

/// Owner whose token callback tries to stop the same vest again.
contract ReenteringOwner {
    FuroVesting public vesting;
    bool public tried;
    bool public innerNotOwner;

    function onTokens() external {
        if (tried) return;
        tried = true;
        try vesting.stopVesting(1, false) {}
        catch (bytes memory reason) {
            innerNotOwner = keccak256(reason) == keccak256(abi.encodeWithSignature("NotOwner()"));
        }
    }

    function go(MockBento bento, CallbackToken token) external {
        vesting = new FuroVesting(bento);
        token.setHook(address(this));
        bento.credit(address(token), address(vesting), 200);
        vesting.seed(1, address(this), address(this), address(token), 0, 100, 1);
        vesting.stopVesting(1, false);
    }
}

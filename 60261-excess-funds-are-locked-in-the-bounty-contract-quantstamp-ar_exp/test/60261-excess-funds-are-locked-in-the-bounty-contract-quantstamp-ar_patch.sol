// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BountyV1.closeBounty adds the
// whole excessAccrued to _accruedFees instead of fee(excessAccrued, true), as the Quantstamp
// recommendation asks. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/60261-excess-funds-are-locked-in-the-bounty-contract-quantstamp-ar.sol";

// Patch verification for finding 60261 (Arkham BountyV1.closeBounty locks 90% of the excess).
// The control (900 of 1,000 excess locked on the original code) is the PoC's own test,
// test/60261-excess-funds-are-locked-in-the-bounty-contract-quantstamp-ar_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding60261PatchTest is Test {
    address internal constant FUNDER = 0x6666666666666666666666666666666666666666;
    address internal constant OWNER = 0x7777777777777777777777777777777777777777;

    /// Same run, patched BountyV1: the owner withdraws the whole 1,000 excess, nothing stays
    /// locked, so the exploit's check that 900 is locked fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("locked"));
        e.run();
        assertEq(e.locked(), 0, "no locked balance recorded");

        // The same sequence the exploit performs (fund 1,000 + 1,000 excess, close, withdraw),
        // step by step against the patched contract.
        BountyToken token = new BountyToken();
        BountyV1 bounty = new BountyV1(token, OWNER);
        token.mint(address(this), 2_000 ether);
        token.approve(address(bounty), 2_000 ether);
        bounty.fund(1, FUNDER, 1_000 ether, 1_000 ether);
        assertEq(token.balanceOf(address(bounty)), 2_000 ether, "bounty holds 2,000");

        bounty.closeBounty(1);
        assertEq(bounty._accruedFees(), 1_000 ether, "whole excess accrued");
        assertEq(token.balanceOf(FUNDER), 1_000 ether, "funder refunded the initial 1,000");

        vm.prank(OWNER);
        bounty.burnAndWithdraw();
        assertEq(token.balanceOf(OWNER), 1_000 ether, "owner withdraws the 1,000 excess");
        assertEq(token.balanceOf(address(bounty)), 0, "nothing locked");
        assertEq(bounty._accruedFees(), 0, "fees paid out");
        console2.log("patched: locked in bounty", token.balanceOf(address(bounty)));
        console2.log("patched: owner withdrew", token.balanceOf(OWNER));
    }

    /// Honest flows still work: a bounty without excess refunds the full funding and accrues
    /// nothing; fees accrue only from excess; closing one bounty leaves another untouched;
    /// the owner-only withdrawal is unchanged.
    function test_patched_closeRefundsAndAccruesOnlyExcess() public {
        BountyToken token = new BountyToken();
        BountyV1 bounty = new BountyV1(token, OWNER);
        address funder2 = address(0xBEEF);
        token.mint(address(this), 1_800 ether);
        token.approve(address(bounty), 1_800 ether);

        bounty.fund(1, FUNDER, 500 ether, 0); // no rejected submissions
        bounty.fund(2, funder2, 1_000 ether, 300 ether); // 300 excess

        bounty.closeBounty(1);
        assertEq(token.balanceOf(FUNDER), 500 ether, "full refund, no excess");
        assertEq(bounty._accruedFees(), 0, "nothing accrued without excess");
        assertEq(token.balanceOf(address(bounty)), 1_300 ether, "bounty 2 untouched");

        bounty.closeBounty(2);
        assertEq(token.balanceOf(funder2), 1_000 ether, "refund capped at the initial amount");
        assertEq(bounty._accruedFees(), 300 ether, "the 300 excess accrued");
        (uint256 amount,,) = bounty._bounties(2);
        assertEq(amount, 0, "bounty emptied");

        vm.expectRevert(bytes("owner"));
        bounty.burnAndWithdraw();

        vm.prank(OWNER);
        bounty.burnAndWithdraw();
        assertEq(token.balanceOf(OWNER), 300 ether, "owner gets the excess");
        assertEq(token.balanceOf(address(bounty)), 0, "contract fully settled");
        assertEq(bounty.fee(1_000 ether, true), 100 ether, "fee() itself unchanged");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): updateTranscoderWithFees
// computes the treasury cut with PreciseMathUtils.percOf, the change Livepeer shipped
// in protocol PR 624. Everything else is the vulnerable file, including Exploit.run
// and the control helper updateTranscoderWithFeesFixed.
import "../patch/src/test/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt.sol";

// Patch verification for finding 27047 (underflow in updateTranscoderWithFees).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/27047-h-01-underflow-in-updatetranscoderwithfees-can-cause-corrupt_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract LivepeerTreasuryUnderflowPatchTest is Test {
    /// Same attack, patched BondingManager: the redeem succeeds, so run()'s
    /// require that the redeem reverted fails and the expiry does not stick.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        FeeToken tok = exp.feeToken();
        TicketBroker br = exp.broker();
        BondingManager bm = exp.bonding();
        address tc = exp.transcoder();

        assertEq(tok.balanceOf(address(br)), 1000 ether, "setup: 1000 FEE escrowed");
        assertEq(tok.balanceOf(tc), 0, "setup: transcoder unpaid");
        assertEq(bm.currentRound(), 10, "setup: round 10");

        vm.expectRevert(bytes("redeem should underflow-revert"));
        exp.run();

        // The require rolls the run back. The ticket is still inside its
        // two-round window, so the fees are escrowed rather than locked.
        assertEq(bm.currentRound(), 10, "round advance rolled back");
        assertEq(tok.balanceOf(address(br)), 1000 ether, "fees still escrowed");
        assertEq(tok.balanceOf(tc), 0, "reverted run paid nothing");
        (,,, bool redeemed, bool expired) = br.tickets(exp.ticketId());
        assertFalse(redeemed, "ticket not redeemed by the reverted run");
        assertFalse(expired, "ticket not expired");

        emit log_named_uint("broker fees after reverted run", tok.balanceOf(address(br)));
        emit log_named_uint("transcoder paid after reverted run", tok.balanceOf(tc));
    }

    /// Honest redeem after a skipped reward: the 10% precise cut is applied and
    /// the transcoder receives the ticket fees.
    function test_patched_skippedRewardRedeemPaysTranscoder() public {
        FeeToken tok = new FeeToken();
        BondingManager bm = new BondingManager(tok);
        TicketBroker br = new TicketBroker(tok, bm);
        bm.setTicketBroker(address(br));
        bm.setTreasuryRewardCutRate(10 ** 26); // 10% at 1e27
        address tc = address(0xCAFE);
        bm.seedTranscoder(tc, 8);
        bm.setCurrentRound(10);

        tok.mint(address(this), 1000 ether);
        tok.approve(address(br), 1000 ether);
        uint256 id = br.seedWinningTicket(tc, 1000 ether, 9);

        br.redeemWinningTicket(id);

        assertEq(tok.balanceOf(tc), 1000 ether, "transcoder paid 1000 FEE");
        assertEq(tok.balanceOf(address(br)), 0, "broker released the fees");
        (uint256 lastReward, uint256 cumFees, ) = bm.transcoders(tc);
        assertEq(lastReward, 10, "lastRewardRound advanced");
        // 10% of 1000 FEE = 100 FEE; cumulativeFees keeps the remaining 900 FEE.
        assertEq(cumFees, 900 ether, "precise 10% treasury cut");
        (,,, bool redeemed, bool expired) = br.tickets(id);
        assertTrue(redeemed, "ticket redeemed");
        assertFalse(expired, "ticket not expired");

        emit log_named_uint("transcoder paid", tok.balanceOf(tc));
        emit log_named_uint("cumulativeFees", cumFees);
        emit log_named_uint("lastRewardRound", lastReward);
    }
}

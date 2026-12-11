// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DividendManager's
// _removePayoutForwardAddress() only calls deleteUser(forwarder) once the forwarder's
// calculatedPayout is 0, as Cyfrin recommended and Remora fixed in commit 7bd2691.
// Everything else is byte-for-byte the vulnerable file, including the Exploit.
import "../patch/src/test/61174-a-single-holder-can-grief-the-payouts-of-all-holders-forwa.sol";

// Patch verification for finding 61174 (removing a shared forwarder wipes payouts owed to
// the other holders forwarding to it). The control (the attack succeeds on the original
// code) is the PoC's own test, test/61174-...-forwa_exp.sol.
//
// Run offline: cd 61174-a-single-holder-can-grief-the-payouts-of-all-holders-forwa_exp && forge test --offline -vv
contract SharedForwarderGriefPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    address internal constant VICTIM = 0x2222222222222222222222222222222222222222;
    address internal constant FORWARDER = 0x3333333333333333333333333333333333333333;

    /// Same attack, patched DividendManager: the attacker's removePayoutForwardAddress()
    /// no longer deletes the drained forwarder, so the 500e6 forwarded during phase 2
    /// (400e6 of it the victim's) stays on its calculatedPayout.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        // run() creates StableCoin (nonce 1), DividendManager (nonce 2), MiniToken (nonce 3).
        DividendManager mgr = DividendManager(vm.computeCreateAddress(address(e), 2));
        assertEq(mgr.getCalculatedPayout(FORWARDER), 500e6, "forwarded payouts kept on the forwarder");
        assertEq(mgr.forwardAddress(ATTACKER), address(0), "attacker's forwarding link still removed");
        assertEq(mgr.forwardAddress(VICTIM), FORWARDER, "victim still forwards");

        assertEq(e.totalWiped(), 0, "nothing wiped");
        assertEq(e.victimLoss(), 0, "victim loses nothing");
        assertEq(MiniToken(e.markerToken()).balanceOf(SINK), 0, "no loss recorded at SINK");
    }

    /// The preserved payout is really recoverable: once the forwarder holds tokens again it
    /// can claim everything forwarded to it, including the victim's share.
    function test_patched_preservedForwardedPayoutIsClaimable() public {
        StableCoin sc = new StableCoin();
        DividendManager mgr = new DividendManager(sc);
        _forwardDrainAndRemove(mgr);
        assertEq(mgr.getCalculatedPayout(FORWARDER), 500e6, "kept after removal");

        // Forwarder becomes a holder again and claims.
        mgr.transferToken(ATTACKER, FORWARDER, 1);
        assertEq(mgr.payoutBalance(FORWARDER), 500e6, "claimable again");
        uint256 before = sc.balanceOf(FORWARDER);
        mgr.claimPayout(FORWARDER);
        assertEq(sc.balanceOf(FORWARDER) - before, 500e6, "forwarder receives the forwarded payouts");
        assertEq(mgr.getCalculatedPayout(FORWARDER), 0, "accumulator emptied by the claim");
    }

    /// Removing a forwarder still works: the link is cleared and the holder is paid directly
    /// again; a forwarder that is owed nothing is still cleaned up.
    function test_patched_removeForwarderStillWorks() public {
        StableCoin sc = new StableCoin();
        DividendManager mgr = new DividendManager(sc);
        mgr.mintTokens(VICTIM, 10);

        // A forwarder that never received anything and holds no tokens, but whose record
        // exists (isHolder set): removal deletes it, as before.
        mgr.mintTokens(FORWARDER, 0);
        assertTrue(mgr.getHolderStatus(FORWARDER), "record exists");
        mgr.setPayoutForwardAddress(VICTIM, FORWARDER);
        mgr.removePayoutForwardAddress(VICTIM);
        assertFalse(mgr.getHolderStatus(FORWARDER), "empty forwarder record deleted");
        assertEq(mgr.forwardAddress(VICTIM), address(0), "link cleared");

        // Payouts now go to the holder itself and can be claimed.
        mgr.fundPayout(100e6);
        assertEq(mgr.payoutBalance(VICTIM), 100e6, "holder paid directly");
        mgr.claimPayout(VICTIM);
        assertEq(sc.balanceOf(VICTIM), 100e6, "holder claims");
    }

    /// The PoC's scenario up to and including the attacker's removal call.
    function _forwardDrainAndRemove(DividendManager mgr) internal {
        mgr.mintTokens(VICTIM, 8);
        mgr.mintTokens(ATTACKER, 1);
        mgr.mintTokens(FORWARDER, 1);
        mgr.setPayoutForwardAddress(VICTIM, FORWARDER);
        mgr.setPayoutForwardAddress(ATTACKER, FORWARDER);
        for (uint256 i = 0; i < 5; ++i) mgr.fundPayout(100e6);
        mgr.claimPayout(FORWARDER);
        mgr.transferToken(FORWARDER, ATTACKER, mgr.balanceOf(FORWARDER));
        for (uint256 i = 0; i < 5; ++i) mgr.fundPayout(100e6);
        assertEq(mgr.contribToCalcPayout(VICTIM), 400e6, "victim's share forwarded in phase 2");
        mgr.removePayoutForwardAddress(ATTACKER);
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): processClaim returns the
// rewards it minted and claimRewards uses that return value as totalRewards, as Audius
// shipped in audius-protocol PR #562. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/11316-h05-rewards-calculation-is-incorrect-when-the-service-provid.sol";

// Patch verification for finding 11316 (DelegateManager.claimRewards counts the pending
// decrease-stake as rewards). The control (the delegator is paid 550 on the original
// code) is the PoC's own test,
// test/11316-h05-rewards-calculation-is-incorrect-when-the-service-provid_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding11316PatchTest is Test {
    /// Same run, patched manager: totalRewards is the 100 minted, so the exploit's check
    /// that it got the inflated 1100 basis fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        DelegateManager mgr = e.mgr();
        Audio token = e.token();

        vm.expectRevert(bytes("paid basis 1100"));
        e.run();

        // Rolled back: the delegator got nothing, the manager still holds its 3000.
        assertEq(token.balanceOf(address(e)), 0, "delegator paid nothing");
        assertEq(token.balanceOf(address(mgr)), 3000 ether, "manager keeps 3000");
        assertEq(mgr.totalRewards(), 0, "nothing recorded");

        // The same claim, made outside the exploit's checks, pays the fair share.
        mgr.claimRewards();
        assertEq(mgr.totalRewards(), 100 ether, "totalRewards = minted 100");
        assertEq(mgr.delegatorCredit(), 50 ether, "delegator credited 50");
        assertEq(mgr.delegatorCredit(), mgr.fairDelegatorCredit(), "credit is the fair credit");
        assertEq(token.balanceOf(address(e)), 50 ether, "delegator received 50, not 550");
        assertEq(token.balanceOf(address(mgr)), 3050 ether, "3000 + 100 minted - 50 paid");
        console2.log("patched totalRewards", mgr.totalRewards());
        console2.log("patched delegator payout", token.balanceOf(address(e)));
    }

    /// Honest flow: every claim credits the delegator its pro-rata share of what that
    /// round minted, and the pending decrease never leaks into the reward total.
    function test_patched_claimsPayOnlyMintedRewards() public {
        Audio token = new Audio();
        DelegateManager mgr = new DelegateManager(token, address(this));
        token.mint(address(mgr), 3000 ether);

        mgr.claimRewards();
        assertEq(mgr.totalRewards(), mgr.FAIR_REWARDS(), "round 1: totalRewards = minted");
        assertEq(mgr.delegatorCredit(), 50 ether, "round 1: 1000 * 100 / 2000");
        assertEq(token.balanceOf(address(this)), 50 ether, "round 1 paid 50");

        // A second round mints another 100. The vulnerable formula would now read
        // 3150 - 2000 = 1150; the patched one still uses the 100 minted.
        mgr.claimRewards();
        assertEq(mgr.totalRewards(), 100 ether, "round 2: totalRewards = minted");
        assertEq(mgr.delegatorCredit(), 50 ether, "round 2: 50 again");
        assertEq(token.balanceOf(address(this)), 100 ether, "two rounds paid 100");

        // Delegator payouts never exceed what was minted: the original 3000 is intact.
        assertEq(token.balanceOf(address(mgr)), 3000 ether + 2 * 100 ether - 100 ether, "principal intact");
        assertGe(token.balanceOf(address(mgr)), 3000 ether, "solvent");
    }
}

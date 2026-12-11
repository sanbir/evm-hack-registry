// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DepositManagerVulnerable._refundEntryFee
// now decrements the referrer's referralRewards credit that _payEntryFee added, the one-line fix
// Majority Games shipped in engage-protocol commit 50a1e6b. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    DepositManagerVulnerable,
    MiniToken,
    Registry,
    Party,
    Referrer
} from "../patch/src/test/65372-depositmanager-refundentryfee-doesnt-deduct-referral-rewards.sol";

// Patch verification for finding 65372 (DepositManager::_refundEntryFee doesn't deduct referral rewards).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/65372-depositmanager-refundentryfee-doesnt-deduct-referral-rewards_exp.sol.
//
// Run: forge test --offline -vv
contract RefundDeductsReferralPatchTest is Test {
    address internal constant ATTACKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant GAME_ID = 1;
    uint256 internal constant TICKET = 100 ether;

    /// Same attack, patched DepositManager: the 5 join+leave sock-puppets leave their referrer
    /// with zero credit, the claim pays nothing, and the Exploit's own harm check reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        vm.expectRevert(bytes("attacker did not extract expected amount"));
        e.run();

        // run() reverted as a whole; replay the attack's steps here to assert the pool state.
        MiniToken token = new MiniToken("Majority Token", "MJT");
        Registry registry = new Registry();
        DepositManagerVulnerable dm = new DepositManagerVulnerable(address(registry));
        Referrer referrer = new Referrer();
        dm.createGamePool(GAME_ID, TICKET, address(token));

        for (uint256 i = 0; i < 3; i++) {
            Party honest = new Party(token, address(dm));
            token.mint(address(honest), TICKET);
            dm.join(GAME_ID, address(honest));
        }
        for (uint256 i = 0; i < 5; i++) {
            Party sock = new Party(token, address(dm));
            token.mint(address(sock), TICKET);
            registry.setReferrer(address(sock), address(referrer));
            dm.join(GAME_ID, address(sock));
            dm.leave(GAME_ID, address(sock));
            assertEq(token.balanceOf(address(sock)), TICKET, "sock fully refunded");
        }
        assertEq(dm.referralRewards(GAME_ID, address(referrer)), 0, "join+leave nets the referrer credit to zero");

        referrer.claimTo(dm, token, GAME_ID, ATTACKER);

        assertEq(token.balanceOf(ATTACKER), 0, "attacker got nothing");
        assertEq(token.balanceOf(address(dm)), 300 ether, "pool keeps all honest deposits");
        assertEq(token.balanceOf(address(dm)), 3 * TICKET, "pool solvent for winners");
    }

    /// Referrals still work: a referred player who stays in the game earns the referrer the
    /// full 2% reward; a referred player who leaves is refunded and removes only their own credit.
    function test_patched_referralRewardsStillPaidForStayingPlayers() public {
        MiniToken token = new MiniToken("Majority Token", "MJT");
        Registry registry = new Registry();
        DepositManagerVulnerable dm = new DepositManagerVulnerable(address(registry));
        Referrer referrer = new Referrer();
        dm.createGamePool(GAME_ID, TICKET, address(token));

        Party stayer = new Party(token, address(dm));
        Party leaver = new Party(token, address(dm));
        token.mint(address(stayer), TICKET);
        token.mint(address(leaver), TICKET);
        registry.setReferrer(address(stayer), address(referrer));
        registry.setReferrer(address(leaver), address(referrer));

        dm.join(GAME_ID, address(stayer));
        dm.join(GAME_ID, address(leaver));
        assertEq(dm.referralRewards(GAME_ID, address(referrer)), 2 * TICKET * 200, "credited for both joins");

        dm.leave(GAME_ID, address(leaver));
        assertEq(token.balanceOf(address(leaver)), TICKET, "leaver refunded in full");
        assertEq(dm.referralRewards(GAME_ID, address(referrer)), TICKET * 200, "only the stayer's credit remains");

        address payout = address(0xBEEF);
        referrer.claimTo(dm, token, GAME_ID, payout);
        assertEq(token.balanceOf(payout), 2 ether, "referrer paid 2% of the staying player's ticket");
        assertEq(token.balanceOf(address(dm)), TICKET - 2 ether, "pool keeps the rest of the stayer's ticket");
        assertEq(dm.referralRewards(GAME_ID, address(referrer)), 0, "claim resets the credit");
    }
}

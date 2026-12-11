// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): sRWA.setApprovalForAll only
// refuses a NEW grant to a blacklisted operator (revoking always works), and sRWA.approve
// refuses blacklisted callers, as Shieldify recommended for H-02. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/64682-h-02-blacklisted-operators-can-not-be-revoked-from-being-an.sol";

// Patch verification for finding 64682 (Shiny sRWA H-02: blacklisted operators cannot be
// revoked and can re-delegate per-token approvals). The control (the attack succeeds on
// the original code) is the PoC's own test,
// test/64682-h-02-blacklisted-operators-can-not-be-revoked-from-being-an_exp.sol.
//
// Run offline: forge test --offline -vv
contract ShinyBlacklistRevokePatchTest is Test {
    /// Same attack, patched sRWA: the victim's revoke of the blacklisted router now goes
    /// through, so the run's "revoke must be blocked" step fails and nothing is stolen.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        sRWA rwa = e.rwa();
        address victim = address(e.victim());
        address attacker = address(e.attacker());
        assertEq(rwa.balanceOf(victim), 3, "setup: victim owns 3 NFTs");
        assertTrue(rwa.isBlacklisted(address(e.router())), "setup: router blacklisted");

        vm.expectRevert(bytes("revoke should have been blocked"));
        e.run();

        // No NFT moved: the victim keeps all 3, the attacker has none.
        assertEq(rwa.balanceOf(victim), 3, "victim keeps NFTs");
        assertEq(rwa.balanceOf(attacker), 0, "attacker got nothing");
        for (uint256 id = 1; id <= 3; id++) {
            assertEq(rwa.ownerOf(id), victim, "owner unchanged");
            assertEq(rwa.getApproved(id), address(0), "no per-token approval");
        }
    }

    /// The victim can remove the blacklisted operator; afterwards the router can no longer
    /// delegate and the attacker cannot pull anything.
    function test_patched_victimCanRevokeBlacklistedOperator() public {
        Exploit e = new Exploit();
        sRWA rwa = e.rwa();
        Victim victim = e.victim();
        RogueRouter router = e.router();
        Attacker attacker = e.attacker();

        assertFalse(victim.tryRevoke(rwa, address(router)), "revoke did not revert");
        assertFalse(rwa.isApprovedForAll(address(victim), address(router)), "operator removed");

        vm.expectRevert(sRWA.Blacklisted.selector);
        router.reApprove(rwa, address(attacker), 1);

        vm.expectRevert(bytes("not approved"));
        attacker.pull(rwa, address(victim), 1);
        assertEq(rwa.balanceOf(address(victim)), 3, "victim keeps NFTs");
    }

    /// Even if the victim never revokes, a blacklisted operator cannot hand out per-token
    /// approvals any more (second half of the recommendation).
    function test_patched_blacklistedOperatorCannotDelegate() public {
        Exploit e = new Exploit();
        sRWA rwa = e.rwa();
        address victim = address(e.victim());
        RogueRouter router = e.router();
        Attacker attacker = e.attacker();
        assertTrue(rwa.isApprovedForAll(victim, address(router)), "operator still set");

        vm.expectRevert(sRWA.Blacklisted.selector);
        router.reApprove(rwa, address(attacker), 1);

        assertEq(rwa.getApproved(1), address(0), "no approval handed out");
        vm.expectRevert(bytes("not approved"));
        attacker.pull(rwa, victim, 1);
        assertEq(rwa.balanceOf(victim), 3, "victim keeps NFTs");
    }

    /// Honest flows still work: grant and revoke an operator, operator-set per-token
    /// approval, transfer; granting a blacklisted operator is still refused.
    function test_patched_approvalsStillWork() public {
        AdminHelper adminH = new AdminHelper();
        sRWA rwa = new sRWA(address(adminH));
        address user = makeAddr("user");
        address op = makeAddr("op");
        address buyer = makeAddr("buyer");
        address bad = makeAddr("bad");
        adminH.mintMany(rwa, user, 2);
        adminH.blacklist(rwa, bad);

        vm.prank(user);
        rwa.setApprovalForAll(op, true);
        assertTrue(rwa.isApprovedForAll(user, op), "operator granted");

        // A non-blacklisted operator can still approve and the approved buyer can transfer.
        vm.prank(op);
        rwa.approve(buyer, 1);
        assertEq(rwa.getApproved(1), buyer, "operator approval set");
        vm.prank(buyer);
        rwa.transferFrom(user, buyer, 1);
        assertEq(rwa.ownerOf(1), buyer, "transfer done");

        // Revoking a non-blacklisted operator still works.
        vm.prank(user);
        rwa.setApprovalForAll(op, false);
        assertFalse(rwa.isApprovedForAll(user, op), "operator revoked");

        // Granting to a blacklisted operator, or approving a blacklisted spender, still reverts.
        vm.prank(user);
        vm.expectRevert(sRWA.Blacklisted.selector);
        rwa.setApprovalForAll(bad, true);
        vm.prank(user);
        vm.expectRevert(sRWA.Blacklisted.selector);
        rwa.approve(bad, 2);

        // Revoking a blacklisted address that holds no approval is a harmless no-op.
        vm.prank(user);
        rwa.setApprovalForAll(bad, false);
        assertFalse(rwa.isApprovedForAll(user, bad), "still not approved");
    }
}

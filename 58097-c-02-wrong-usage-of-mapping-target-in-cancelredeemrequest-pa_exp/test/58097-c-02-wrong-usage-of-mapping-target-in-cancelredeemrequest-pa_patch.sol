// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): redeem requests are keyed by
// owner (`req.byOwner[owner]`), the caller must be the operator, and an operator acting
// for another owner needs that owner's allowance - Astrolab's fix (fix-review commit f34c311).
// The Exploit and the attack it runs are byte-for-byte the vulnerable file's.
import "../patch/src/test/58097-c-02-wrong-usage-of-mapping-target-in-cancelredeemrequest-pa.sol";

// Patch verification for finding 58097 (Astrolab C-02, cancelRedeemRequest burns another
// user's shares). The control (the attack succeeds on the original code) is the PoC's own
// test, test/58097-c-02-wrong-usage-of-mapping-target-in-cancelredeemrequest-pa_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding58097PatchTest is Test {
    address internal constant VICTIM = 0x000000000000000000000000000000000000bEEF;
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant ATTACKER = address(0xA77AC);
    address internal constant OPERATOR = address(0x0BE7);

    uint256 internal constant PRICE_LOW = 15e17; // 1.5
    uint256 internal constant PRICE_HIGH = 2e18; // 2.0

    /// Same attack, patched vault: cancelRedeemRequest(attacker, victim) now reads the
    /// victim's (empty) request instead of the attacker's own, so it reverts and the whole
    /// run() is rolled back - no victim share is burned.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        As4626Vault vault = e.vault();
        LossMarker marker = e.marker();

        vm.expectRevert(abi.encodeWithSelector(Errors.AmountTooLow.selector, 0));
        e.run();

        assertEq(e.victimBurned(), 0, "no victim shares burned");
        assertEq(marker.balanceOf(SINK), 0, "no loss recorded");
        assertEq(vault.totalSupply(), 0, "run() fully rolled back");

        // The same steps, driven one by one so the victim's holdings survive the revert.
        vault.mintShares(VICTIM, 1000e18);
        vault.mintShares(ATTACKER, 1000e18);
        vault.syncNav(PRICE_LOW);
        vm.prank(ATTACKER);
        vault.requestRedeem(1000e18, ATTACKER, ATTACKER); // the attacker's own request at 1.5
        vault.syncNav(PRICE_HIGH);

        vm.prank(ATTACKER);
        vm.expectRevert(abi.encodeWithSelector(Errors.AmountTooLow.selector, 0));
        vault.cancelRedeemRequest(ATTACKER, VICTIM);

        assertEq(vault.balanceOf(VICTIM), 1000e18, "victim keeps all 1000 shares");
        emit log_named_uint("victim shares after the patched attack", vault.balanceOf(VICTIM));
    }

    /// The allowance half of the fix: even when the victim has an open request of their own,
    /// a stranger cannot cancel it (and trigger the opportunity-cost burn) for them.
    function test_patched_strangerCannotCancelVictimRequest() public {
        As4626Vault vault = new As4626Vault();
        vault.mintShares(VICTIM, 1000e18);
        vault.syncNav(PRICE_LOW);
        vm.prank(VICTIM);
        vault.requestRedeem(400e18, VICTIM, VICTIM);
        vault.syncNav(PRICE_HIGH);

        // as operator, without any allowance over the victim's shares
        vm.prank(ATTACKER);
        vm.expectRevert(Errors.Unauthorized.selector);
        vault.cancelRedeemRequest(ATTACKER, VICTIM);

        // naming the victim as operator does not work either: the caller must be the operator
        vm.prank(ATTACKER);
        vm.expectRevert(Errors.Unauthorized.selector);
        vault.cancelRedeemRequest(VICTIM, VICTIM);

        // nor can a stranger open a request that escrows the victim's shares
        vm.prank(ATTACKER);
        vm.expectRevert(Errors.Unauthorized.selector);
        vault.requestRedeem(100e18, ATTACKER, VICTIM);

        assertEq(vault.balanceOf(VICTIM), 600e18, "victim balance untouched (1000 - 400 escrowed)");
    }

    /// Honest owner flow: request at 1.5, price rises to 2.0, cancel. The opportunity-cost
    /// burn (400 * 0.5 = 200) now hits the owner who made the request, as designed.
    /// (The PoC's vault double has no path that returns escrowed shares on cancel, so the
    /// 400 escrowed shares stay with the vault; only the burn is asserted.)
    function test_patched_ownerCancelBurnsOwnOpportunityCost() public {
        As4626Vault vault = new As4626Vault();
        vault.mintShares(VICTIM, 1000e18);
        vault.syncNav(PRICE_LOW);
        vm.prank(VICTIM);
        vault.requestRedeem(400e18, VICTIM, VICTIM);
        assertEq(vault.balanceOf(VICTIM), 600e18, "400 escrowed");

        vault.syncNav(PRICE_HIGH);
        vm.prank(VICTIM);
        vault.cancelRedeemRequest(VICTIM, VICTIM);

        assertEq(vault.balanceOf(VICTIM), 400e18, "200 opportunity cost burned from the owner's own 600 free shares");
        assertEq(vault.totalSupply(), 800e18, "200 burned");

        // the request is consumed: a second cancel has nothing to cancel
        vm.prank(VICTIM);
        vm.expectRevert(abi.encodeWithSelector(Errors.AmountTooLow.selector, 0));
        vault.cancelRedeemRequest(VICTIM, VICTIM);
    }

    /// An operator the owner approved can still request and cancel on the owner's behalf.
    function test_patched_approvedOperatorActsForOwner() public {
        As4626Vault vault = new As4626Vault();
        vault.mintShares(VICTIM, 1000e18);
        vm.prank(VICTIM);
        vault.approve(OPERATOR, 400e18);

        vault.syncNav(PRICE_LOW);
        vm.prank(OPERATOR);
        vault.requestRedeem(400e18, OPERATOR, VICTIM);
        assertEq(vault.balanceOf(VICTIM), 600e18, "owner's 400 escrowed by the operator");

        vault.syncNav(PRICE_HIGH);
        vm.prank(OPERATOR);
        vault.cancelRedeemRequest(OPERATOR, VICTIM);
        assertEq(vault.balanceOf(VICTIM), 400e18, "200 opportunity cost burned from the owner");
    }
}

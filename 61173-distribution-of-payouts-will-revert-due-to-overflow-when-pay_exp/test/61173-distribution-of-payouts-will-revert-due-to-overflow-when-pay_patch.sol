// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DividendManager stores
// calculatedPayout as a uint128 and casts the payout sum with SafeCast.toUint128, the
// wider type Cyfrin's recommendation asks for. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the claim it runs.
import "../patch/src/test/61173-distribution-of-payouts-will-revert-due-to-overflow-when-pay.sol";

// Patch verification for finding 61173 (Remora DividendManager.payoutBalance uint64 cast).
// The control (the claim reverts and the pot is stuck on the original code) is the PoC's
// own test, test/61173-distribution-of-payouts-will-revert-due-to-overflow-when-pay_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61173PatchTest is Test {
    uint256 internal constant POT = 4 * 50e6 + 50 ether;

    /// Same run, patched manager: the claim no longer reverts, so the exploit's check that
    /// it did (require(reverted, "claim reverted")) fails. The holder can then claim the
    /// whole pot, the four 6-decimal payouts and the 50e18 one together.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Stable token = e.token();
        DividendManager manager = e.manager();
        assertEq(token.balanceOf(address(manager)), POT, "setup: pot in the manager");

        vm.expectRevert(bytes("claim reverted"));
        e.run();

        // The same claim the exploit makes now succeeds and pays every unpaid distribution.
        uint256 paid = manager.claim(address(e));
        assertEq(paid, POT, "claim returns the whole pot");
        assertGt(paid, type(uint64).max, "the sum is above uint64 max");
        assertEq(token.balanceOf(address(e)), POT, "holder received the pot");
        assertEq(token.balanceOf(address(manager)), 0, "nothing stuck in the manager");
        assertTrue(manager.claimed(), "claim recorded");
        assertEq(uint256(manager.holderStatus(address(e))), POT, "calculatedPayout holds the full sum");
        console2.log("patched claim paid");
        console2.log(paid);
    }

    /// The patched manager still sums every unpaid distribution and pays the exact amount
    /// to a regular holder; calculatedPayout records it without truncation.
    function test_patched_claimPaysEveryUnpaidDistribution() public {
        address holder = makeAddr("holder");
        Stable token = new Stable();
        DividendManager manager = new DividendManager(token);
        manager.configure(holder);
        token.mint(address(manager), POT);

        // payoutBalance walks index 4 down to 0: 50e18 + 4 * 50e6.
        uint256 paid = manager.claim(holder);
        assertEq(paid, 50 ether + 200e6, "five distributions summed");
        assertEq(token.balanceOf(holder), POT, "holder paid in full");
        assertEq(token.balanceOf(address(manager)), 0, "manager emptied");
        assertEq(uint256(manager.holderStatus(holder)), POT, "recorded payout");
        assertEq(manager.payRangeStart(), 4, "range unchanged");
        assertEq(manager.payRangeEnd(), 0, "range unchanged");
    }
}

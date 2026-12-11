// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Referrals.updateStartReferrerFeeP
// reverts AboveMax only when the value is ABOVE MAX_START_REFERRER_FEE_P (`>` instead of `<=`),
// the comparison gTrade ships in ReferralsUtils. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/37791-h-02-referralsutilsupdatestartreferrerfeep-implements-wrong.sol";

// Patch verification for finding 37791 (updateStartReferrerFeeP implements the wrong check).
// The control (the inverted check pays the whole budget on the original code) is the PoC's
// own test, test/37791-h-02-referralsutilsupdatestartreferrerfeep-implements-wrong_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37791PatchTest is Test {
    /// Same run, patched setter: the 50% cap is accepted, so the exploit's check that the cap
    /// was rejected fails and the whole run is rolled back. 100% can no longer be stored.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        ERC20 token = e.token();
        Referrals refs = e.referrals();
        address referrer = address(e.referrer());

        vm.expectRevert(bytes("the 50% cap was accepted"));
        e.run();

        // Nothing was paid: the referrals pool keeps the whole 1000 DAI budget.
        assertEq(token.balanceOf(referrer), 0, "referrer paid nothing");
        assertEq(token.balanceOf(address(refs)), 1000 ether, "pool keeps 1000 DAI");
        assertEq(refs.startReferrerFeeP(), 0, "run rolled back");
        assertFalse(e.capRejected(), "flag rolled back");

        // The exploit's second step, governance storing 100%, now reverts AboveMax.
        uint256 hundredPercent = refs.PRECISION();
        vm.prank(address(e)); // the Exploit is the Referrals governance
        vm.expectRevert(AboveMax.selector);
        refs.updateStartReferrerFeeP(hundredPercent);
        assertEq(refs.startReferrerFeeP(), 0, "100% not stored");

        // Even the worst fee governance can now store (the 50% cap) pays at most half.
        uint256 cap = refs.MAX_START_REFERRER_FEE_P();
        vm.prank(address(e));
        refs.updateStartReferrerFeeP(cap);
        refs.distributeReferralReward(1000 ether);
        assertEq(token.balanceOf(referrer), 500 ether, "capped half");
        assertEq(token.balanceOf(address(refs)), 500 ether, "protocol keeps half");
        console2.log("referrer paid at the cap (DAI wei)");
        console2.log(token.balanceOf(referrer));
    }

    /// The patched setter, in the default mode the PoC deploys (fixedMode = false), accepts the
    /// whole in-range interval [0, cap], rejects everything above it, stays gov-only, and the
    /// distribution pays budget * fee / 1e10.
    function test_patched_inRangeFeesAreStoredAndPaid() public {
        ERC20 token = new ERC20();
        Referrer r = new Referrer();
        Referrals refs = new Referrals(token, address(this), address(r), false);
        token.mint(address(refs), 1000 ether);

        refs.updateStartReferrerFeeP(0);
        assertEq(refs.startReferrerFeeP(), 0, "0 stored");
        refs.updateStartReferrerFeeP(2e9); // 20%
        assertEq(refs.startReferrerFeeP(), 2e9, "20% stored");
        refs.updateStartReferrerFeeP(refs.MAX_START_REFERRER_FEE_P()); // exactly the cap
        assertEq(refs.startReferrerFeeP(), 5e9, "cap stored");

        vm.expectRevert(AboveMax.selector);
        refs.updateStartReferrerFeeP(5e9 + 1);
        vm.expectRevert(AboveMax.selector);
        refs.updateStartReferrerFeeP(1e10);
        assertEq(refs.startReferrerFeeP(), 5e9, "still the cap");

        vm.prank(address(0xBEEF));
        vm.expectRevert(bytes("gov"));
        refs.updateStartReferrerFeeP(1e9);

        refs.updateStartReferrerFeeP(2e9);
        refs.distributeReferralReward(100 ether);
        assertEq(token.balanceOf(address(r)), 20 ether, "20% of 100");
        assertEq(refs.paid(), 20 ether, "paid recorded");
        assertEq(token.balanceOf(address(refs)), 980 ether, "rest stays in the pool");
    }
}

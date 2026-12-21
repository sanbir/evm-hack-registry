// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// Patched MergeTgt: onTokenTransfer rejects a deposit once total TGT would pass
// TGT_TO_EXCHANGE, and also once the quoted TITN would pass the TITN held.
// THORWallet PR #2 (commits cfc06a9 and a6f64ad). The Exploit is unchanged.
import "../patch/src/test/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du.sol";

// The control (the over-deposit succeeds on the original code) is the PoC's own test,
// test/55396-h-1-mergetgt-has-no-handling-if-tgttoexchange-is-exceeded-du_exp.sol.
//
// Run offline from this folder: forge test --offline -vv
contract MergeTgtOverSubscribePatchTest is Test {
    /// Same two deposits. The second one is 99 TGT over TGT_TO_EXCHANGE, so run()
    /// reverts and neither deposit is kept.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        MergeTgt merge = exp.merge();
        UserActor user1 = exp.user1();
        UserActor user2 = exp.user2();
        MockERC20 tgt = exp.tgt();
        MockERC20 titn = exp.titn();

        assertEq(titn.balanceOf(address(merge)), merge.TITN_ARB(), "setup: full TITN reserve");
        assertEq(tgt.balanceOf(address(user1)), exp.U1_TGT(), "setup: user1 TGT");
        assertEq(tgt.balanceOf(address(user2)), exp.U2_TGT(), "setup: user2 TGT");
        assertEq(merge.totalTgtDeposited(), 0, "setup: nothing deposited");

        vm.expectRevert(MergeTgt.TGTExceeded.selector);
        exp.run();

        assertEq(titn.balanceOf(address(merge)), merge.TITN_ARB(), "TITN reserve unchanged");
        assertEq(titn.balanceOf(address(user1)), 0, "user1 received no TITN");
        assertEq(titn.balanceOf(address(user2)), 0, "user2 received no TITN");
        assertEq(merge.claimableTitnPerUser(address(user1)), 0, "no claimable booked for user1");
        assertEq(merge.claimableTitnPerUser(address(user2)), 0, "no claimable booked for user2");
        assertEq(merge.totalTitnClaimable(), 0, "total claimable stays 0");
        assertEq(merge.totalTgtDeposited(), 0, "no TGT recorded");
        assertEq(tgt.balanceOf(address(merge)), 0, "no TGT left in MergeTgt");
        assertEq(tgt.balanceOf(address(user1)), exp.U1_TGT(), "user1 keeps TGT");
        assertEq(tgt.balanceOf(address(user2)), exp.U2_TGT(), "user2 keeps TGT");
    }

    /// A deposit of exactly TGT_TO_EXCHANGE is accepted and claims the full TITN_ARB.
    /// One extra wei of TGT is rejected, and the in-cap deposit stays claimable.
    function test_patched_fullCapDepositClaimsAllTitn() public {
        MockERC20 tgt = new MockERC20("TGT", "TGT");
        MockERC20 titn = new MockERC20("TITN", "TITN");
        MergeTgt merge = new MergeTgt(address(tgt), address(titn));

        titn.mint(address(this), merge.TITN_ARB());
        titn.approve(address(merge), merge.TITN_ARB());
        merge.depositTitn(merge.TITN_ARB());

        uint256 cap = merge.TGT_TO_EXCHANGE();
        tgt.mint(address(this), cap + 1);
        tgt.approve(address(merge), cap + 1);

        merge.depositTgt(address(this), cap);
        assertEq(merge.totalTgtDeposited(), cap, "cap filled");
        assertEq(merge.claimableTitnPerUser(address(this)), merge.TITN_ARB(), "full quote");

        vm.expectRevert(MergeTgt.TGTExceeded.selector);
        merge.depositTgt(address(this), 1);
        assertEq(merge.totalTgtDeposited(), cap, "over-cap deposit not recorded");
        assertEq(tgt.balanceOf(address(merge)), cap, "extra TGT not taken");

        merge.claimTitn(merge.TITN_ARB());
        assertEq(titn.balanceOf(address(this)), merge.TITN_ARB(), "claimer received TITN_ARB");
        assertEq(titn.balanceOf(address(merge)), 0, "reserve paid out");
        assertEq(merge.claimableTitnPerUser(address(this)), 0, "claimable cleared");
        assertEq(merge.totalTitnClaimed(), merge.TITN_ARB(), "claimed total");
    }
}

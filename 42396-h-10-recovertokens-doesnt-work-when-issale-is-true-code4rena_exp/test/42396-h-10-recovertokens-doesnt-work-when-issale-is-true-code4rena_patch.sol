// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): creatorClaimSoldTokens
// sets redeemedDepositTokens = depositTokenAmount, the accounting update Locke
// shipped in commit 23c13f2. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the run it performs.
import "../patch/src/test/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena.sol";

// Patch verification for finding 42396 (recoverTokens broken after a sale claim).
// The control (the excess stays locked on the original code) is the PoC's own test,
// test/42396-h-10-recovertokens-doesnt-work-when-issale-is-true-code4rena_exp.sol.
//
// Run offline: forge test --offline -vv
contract StreamingRecoverTokensSalePatchTest is Test {
    /// Same run, patched Locke: the sale claim records redeemedDepositTokens = 1000,
    /// so the run's check that redeemedDepositTokens is still 0 reverts and the
    /// 200 excess is not left locked by a completed claim.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 depositTok = e.depositTok();
        Locke stream = e.stream();

        assertEq(depositTok.balanceOf(address(stream)), 1200, "setup: deposit + excess");
        assertEq(stream.redeemedDepositTokens(), 0, "setup: nothing redeemed yet");

        vm.expectRevert(bytes("redeemed still 0"));
        e.run();

        // run() rolled back: the sale claim never stuck, so the 200 is not locked
        // behind a completed claim with stale accounting.
        assertEq(depositTok.balanceOf(address(stream)), 1200, "stream still holds deposit + excess");
        assertEq(depositTok.balanceOf(address(e)), 0, "creator received nothing");
        assertEq(stream.claimedDepositTokens(), false, "sale claim rolled back");
        assertEq(stream.redeemedDepositTokens(), 0, "redeemed rolled back");
        assertEq(stream.depositTokenAmount(), 1000, "deposit amount unchanged");
    }

    /// After a sale claim the creator can still recover leftover deposit tokens,
    /// and a second claim is rejected.
    function test_patched_saleClaimThenRecoverExcess() public {
        MockERC20 depositTok = new MockERC20();
        MockERC20 rewardTok = new MockERC20();
        Locke stream = new Locke(address(this), address(depositTok), address(rewardTok));
        stream.seedSale(1000, 200);

        stream.creatorClaimSoldTokens(address(this));
        assertEq(depositTok.balanceOf(address(this)), 1000, "creator received sold deposits");
        assertEq(depositTok.balanceOf(address(stream)), 200, "excess remains");
        assertEq(stream.claimedDepositTokens(), true, "claimed once");
        assertEq(stream.redeemedDepositTokens(), 1000, "sale claim recorded as redeemed");
        assertEq(stream.depositTokenAmount(), 1000, "depositTokenAmount kept");

        stream.recoverTokens(address(depositTok), address(this));
        assertEq(depositTok.balanceOf(address(this)), 1200, "sold deposits plus recovered excess");
        assertEq(depositTok.balanceOf(address(stream)), 0, "stream emptied");

        vm.expectRevert(bytes("claimed"));
        stream.creatorClaimSoldTokens(address(this));
    }

    /// recoverTokens still returns only the excess while the sold deposits are
    /// still sitting in the stream, and a non-creator cannot call it.
    function test_patched_recoverExcessBeforeSaleClaim() public {
        MockERC20 depositTok = new MockERC20();
        MockERC20 rewardTok = new MockERC20();
        Locke stream = new Locke(address(this), address(depositTok), address(rewardTok));
        stream.seedSale(1000, 200);

        stream.recoverTokens(address(depositTok), address(this));
        assertEq(depositTok.balanceOf(address(this)), 200, "only excess recovered");
        assertEq(depositTok.balanceOf(address(stream)), 1000, "sold deposits stay");
        assertEq(stream.redeemedDepositTokens(), 0, "nothing redeemed yet");

        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("!creator"));
        stream.recoverTokens(address(depositTok), address(0xB0B));
        assertEq(depositTok.balanceOf(address(stream)), 1000, "non-creator recovered nothing");
    }
}

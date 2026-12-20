// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): YieldRewards now
// shares each reward leg by the YBT a YT position is still worth, and divides
// the index by the YBT still held by the PT, as the Cantina finding recommends
// (Pendle's YT reward-share formula). Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/53034-wrong-reward-distribution-formula-yt-holders-can-get-more-re.sol";

// Patch verification for finding 53034 (YT reward index ignores claimed YBT).
// The control (Alice 56.25, Bob 43.75 on the original code) is the PoC's own test,
// test/53034-wrong-reward-distribution-formula-yt-holders-can-get-more-re_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53034PatchTest is Test {
    /// Same run, patched book: the second 37.5 is split 12.5 / 25 by remaining
    /// YBT worth, Alice's claimed 25 YBT still earns 12.5 privately, and both
    /// finish at 50. The exploit's require(alicePaid == 56.25) then reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        YieldRewards book = e.book();
        RewardToken reward = e.reward();
        address bob = e.bob();

        vm.expectRevert(bytes("alice"));
        e.run();

        // The run was rolled back: neither holder was paid the unfair split.
        assertEq(reward.balanceOf(address(e)), 0, "alice unpaid");
        assertEq(reward.balanceOf(bob), 0, "bob unpaid");
        assertEq(e.alicePaid(), 0, "alicePaid unset");
        assertEq(e.bobPaid(), 0, "bobPaid unset");

        // Replay the same steps without the exploit's buggy asserts: both get 50.
        book.distribute(50 ether);
        book.accrue(address(e));
        book.accrue(bob);
        book.claimYbt(address(e), 25 ether);
        book.distribute(37.5 ether);
        book.accrue(address(e));
        book.accrue(bob);
        book.payPrivateYbtReward(address(e), 12.5 ether);
        uint256 alicePaid = book.payout(address(e));
        uint256 bobPaid = book.payout(bob);
        assertEq(alicePaid, 50 ether, "alice fair after claim");
        assertEq(bobPaid, 50 ether, "bob fair after claim");
        assertEq(reward.balanceOf(address(e)), 50 ether, "alice 50");
        assertEq(reward.balanceOf(bob), 50 ether, "bob 50");
        console2.log("patched alice", alicePaid);
        console2.log("patched bob", bobPaid);
    }

    /// Honest paths still work: no early claim pays 50 each, and a first-leg
    /// accrue still credits 25 before anyone claims YBT.
    function test_patched_noEarlyClaimAndFirstLegStillWork() public {
        Exploit e = new Exploit();
        (uint256 alice, uint256 bobPaid) = e.runFair();
        assertEq(alice, 50 ether, "alice fair");
        assertEq(bobPaid, 50 ether, "bob fair");
        assertEq(e.reward().balanceOf(address(e)), 50 ether, "alice 50");
        assertEq(e.reward().balanceOf(e.bob()), 50 ether, "bob 50");

        Exploit e2 = new Exploit();
        e2.book().distribute(50 ether);
        e2.book().accrue(address(e2));
        e2.book().accrue(e2.bob());
        (uint256 aliceFirst,) = e2.book().users(address(e2));
        (uint256 bobFirst,) = e2.book().users(e2.bob());
        assertEq(aliceFirst, 25 ether, "alice first leg");
        assertEq(bobFirst, 25 ether, "bob first leg");
        assertEq(e2.book().ptYbt(), 100 ether, "pt still holds 100");
    }
}

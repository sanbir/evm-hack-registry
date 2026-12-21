// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Staking.totalAssets
// subtracts pendingTotal from the token balance, as Pashov recommended for
// Coinflip C-01. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the run it performs.
import "../patch/src/test/55502-c-01-pending-payouts-excluded-from-total-balance-cause-incor.sol";

// Patch verification for finding 55502 (pending payouts counted as staker equity).
// The control (the staker withdraws 1100 on the original code) is the PoC's own test,
// test/55502-c-01-pending-payouts-excluded-from-total-balance-cause-incor_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55502PatchTest is Test {
    /// Same run, patched Staking: the 1000 shares are priced at 900, so the
    /// exploit's check that it withdrew 1100 fails and the inflated payout is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        Staking staking = e.staking();

        vm.expectRevert(bytes("withdrew 1100"));
        e.run();

        // The whole run rolled back: the staker took nothing and the pool still holds 1100.
        assertEq(token.balanceOf(address(e)), 0, "staker took nothing");
        assertEq(token.balanceOf(address(staking)), 1100, "pool still holds 1100");
        assertEq(staking.pendingTotal(), 0, "run rolled back");
        assertEq(staking.shares(address(e)), 1000, "shares still outstanding");

        // The same steps outside the reverting run: failed payout, then withdraw.
        bool paid = staking.transferPayout(address(token), e.winner(), 200);
        uint256 out = staking.withdraw(address(e));
        assertFalse(paid, "payout failed");
        assertEq(out, 900, "patched withdraw pays 900");
        assertEq(token.balanceOf(address(e)), 900, "staker received 900");
        assertEq(token.balanceOf(address(staking)), 200, "200 left for the winner");
        assertEq(staking.pendingTotal(), 200, "winner still owed 200");
    }

    /// Honest flows still work: a successful payout leaves 900, a failed payout
    /// prices shares at 900, and a withdraw with no pending payout pays the full balance.
    function test_patched_withdrawPaysFairShare() public {
        Asset token = new Asset();
        address winner = address(0xBEEF);
        token.blockRecipient(winner);
        Staking staking = new Staking(token, address(this));
        token.mint(address(staking), 1100);

        bool paid = staking.transferPayout(address(token), winner, 200);
        assertFalse(paid, "payout failed");
        assertEq(staking.totalAssets(), 900, "assets exclude pending 200");
        uint256 out = staking.withdraw(address(this));
        assertEq(out, 900, "staker paid 900");
        assertEq(token.balanceOf(address(this)), 900, "staker received 900");
        assertEq(token.balanceOf(address(staking)), 200, "200 left for the winner");

        Asset token2 = new Asset();
        address winner2 = address(0xCAFE);
        Staking staking2 = new Staking(token2, address(this));
        token2.mint(address(staking2), 1100);
        bool paid2 = staking2.transferPayout(address(token2), winner2, 200);
        assertTrue(paid2, "payout succeeded");
        assertEq(token2.balanceOf(winner2), 200, "winner paid 200");
        assertEq(staking2.pendingTotal(), 0, "nothing pending");
        assertEq(staking2.totalAssets(), 900, "assets are the remaining 900");
        uint256 out2 = staking2.withdraw(address(this));
        assertEq(out2, 900, "staker paid remaining 900");
        assertEq(token2.balanceOf(address(staking2)), 0, "pool emptied after a paid winner");

        Asset token3 = new Asset();
        Staking staking3 = new Staking(token3, address(this));
        token3.mint(address(staking3), 1000);
        assertEq(staking3.totalAssets(), 1000, "no pending: full balance");
        uint256 out3 = staking3.withdraw(address(this));
        assertEq(out3, 1000, "full withdraw with no pending payout");
        assertEq(token3.balanceOf(address(this)), 1000, "staker received 1000");
    }
}

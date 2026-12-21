// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): IWrongBoost and
// _tryToBoost call activateBoost(address user, bytes pubkey), as Pashov H-05
// recommends. The Exploit is otherwise the same run, including the require
// that the one-argument call reverted.
import {
    Bgt,
    Exploit,
    IWrongBoost,
    Reward,
    Staker
} from "../patch/src/test/55115-h-05-incorrect-activateboost-interface-is-used-pashov-audit.sol";

// Patch verification for finding 55115 (Staker calls the one-arg activateBoost).
// The control (the 7 stays in the vault on the original code) is the PoC's own
// test, test/55115-h-05-incorrect-activateboost-interface-is-used-pashov-audit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55115PatchTest is Test {
    /// Same run, patched staker: poke pays the 7, so the run's check that the
    /// boost reverted fails and the mint is rolled back. Replaying the calls
    /// without that check pays the user and empties the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Reward token = e.token();
        Bgt bgt = e.bgt();
        Staker staker = e.staker();

        vm.expectRevert(abi.encodeWithSignature("Error(string)", "boost should revert"));
        e.run();

        assertEq(token.balanceOf(address(bgt)), 0, "vault not left holding 7");
        assertEq(token.balanceOf(address(this)), 0, "caller balance rolled back");
        assertEq(e.stuck(), 0, "stuck rolled back");
        assertEq(e.paid(), 0, "paid rolled back");
        assertFalse(e.boosted(), "boosted rolled back");

        token.mint(address(bgt), 7 ether);
        staker.setBoost(7 ether, 8192);
        staker.poke(address(this));
        assertEq(token.balanceOf(address(this)), 7 ether, "user received 7");
        assertEq(token.balanceOf(address(bgt)), 0, "vault empty");
        console2.log("patched poke paid", token.balanceOf(address(this)));
        console2.log("patched vault", token.balanceOf(address(bgt)));
    }

    /// The threshold still gates the call. At 8191, or with an empty queue, the
    /// vault keeps the 7. Once queued is 7 and blockDelta is 8192, poke pays the
    /// user 7, the same result as pokeFixed.
    function test_patched_pokePaysOnlyWhenQueuedPastThreshold() public {
        Reward token = new Reward();
        Bgt bgt = new Bgt(token);
        Staker staker = new Staker(IWrongBoost(address(bgt)), address(0xBEEF));
        token.mint(address(bgt), 7 ether);

        staker.setBoost(7 ether, 8191);
        staker.poke(address(this));
        assertEq(token.balanceOf(address(this)), 0, "at 8191 nothing is paid");
        assertEq(token.balanceOf(address(bgt)), 7 ether, "vault unchanged at the threshold");
        assertEq(staker.blockDelta(), 8191, "delta stored");

        staker.setBoost(0, 8192);
        staker.poke(address(this));
        assertEq(token.balanceOf(address(this)), 0, "empty queue pays nothing");
        assertEq(token.balanceOf(address(bgt)), 7 ether, "vault still holds 7");
        assertEq(staker.queued(), 0, "queue stored");

        staker.setBoost(7 ether, 8192);
        staker.poke(address(this));
        assertEq(token.balanceOf(address(this)), 7 ether, "user received 7");
        assertEq(token.balanceOf(address(bgt)), 0, "vault empty");
        assertEq(staker.queued(), 7 ether, "queued unchanged");
        assertEq(staker.blockDelta(), 8192, "delta unchanged");
        assertEq(staker.validator(), address(0xBEEF), "validator unchanged");
        assertEq(address(staker.rewardCache()), address(bgt), "reward cache unchanged");

        Reward token2 = new Reward();
        Bgt bgt2 = new Bgt(token2);
        Staker staker2 = new Staker(IWrongBoost(address(bgt2)), address(0xBEEF));
        token2.mint(address(bgt2), 7 ether);
        staker2.setBoost(7 ether, 8192);
        staker2.pokeFixed(address(this));
        assertEq(token2.balanceOf(address(this)), 7 ether, "pokeFixed pays the same 7");
        assertEq(token2.balanceOf(address(bgt2)), 0, "pokeFixed empties the vault");
        console2.log("patched threshold poke paid", token.balanceOf(address(this)));
    }
}

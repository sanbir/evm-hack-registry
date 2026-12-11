// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Duel.joinDuel reuses the
// option token already stored for (duelId, optionIndex) and deploys a new one only for
// the option's first joiner, as Zokyo recommends. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/45831-users-can-lose-all-their-rewards-even-if-their-option-won-th.sol";

// Patch verification for finding 45831 (Filament: a second joiner replaces the option token).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/45831-users-can-lose-all-their-rewards-even-if-their-option-won-th_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45831PatchTest is Test {
    /// Same attack, patched Duel: Bob is minted on Alice's token, so the shares are
    /// 1/2 and 1/2. run() requires Alice's share to be 0 and reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Duel duel = e.duel();
        USDC usdc = e.usdc();
        address alice = address(e.alice());
        address aliceToken = duel.optionIndexToOptionToken("1", 0);
        assertEq(IERC20View(aliceToken).balanceOf(alice), 1000 ether, "setup: alice holds her option token");

        vm.expectRevert(bytes("alice share is 0"));
        e.run();

        // Rolled back: Bob did not take the pot, Alice's stake is still in it.
        assertEq(usdc.balanceOf(address(e)), 1000 ether, "bob keeps only his own 1000");
        assertEq(usdc.balanceOf(address(duel)), 1000 ether, "alice's 1000 still in the duel");
        assertEq(duel.pot(), 1000 ether, "pot");

        // The same two steps without run()'s checks: Bob joins Alice's option, then payout.
        vm.prank(address(e));
        duel.joinDuel("1", 0, "YES", 1000 ether);
        assertEq(duel.optionIndexToOptionToken("1", 0), aliceToken, "mapping still points at Alice's token");
        assertEq(IERC20View(aliceToken).balanceOf(address(e)), 1000 ether, "bob minted on the same token");
        assertEq(IERC20View(aliceToken).totalSupply(), 2000 ether, "supply covers both bettors");

        duel.distribute(alice, address(e));
        assertEq(duel.lastShareA(), 5e17, "alice share 1/2");
        assertEq(duel.lastShareB(), 5e17, "bob share 1/2");
        assertEq(usdc.balanceOf(alice), 1000 ether, "alice paid her half of the pot");
        assertEq(usdc.balanceOf(address(e)), 1000 ether, "bob: no profit");
        console2.log("patched payout alice", usdc.balanceOf(alice));
        console2.log("patched payout bob", usdc.balanceOf(address(e)));
    }

    /// The patched joinDuel still works for honest bettors: stakes on the same option
    /// share one token pro rata, and a different option index gets its own token.
    function test_patched_sameOptionSharesOneToken() public {
        USDC usdc = new USDC();
        Duel duel = new Duel(usdc);
        Bettor alice = new Bettor(usdc, duel);
        Bettor bob = new Bettor(usdc, duel);
        usdc.mint(address(alice), 1000 ether);
        usdc.mint(address(bob), 3000 ether);
        alice.approve();
        bob.approve();

        alice.join(1000 ether);
        address token = duel.optionIndexToOptionToken("1", 0);
        assertTrue(token != address(0), "first joiner deploys the option token");
        bob.join(3000 ether);
        assertEq(duel.optionIndexToOptionToken("1", 0), token, "second joiner reuses it");
        assertEq(IERC20View(token).totalSupply(), 4000 ether, "one supply for the option");

        // Another option index of the same duel gets its own token.
        usdc.mint(address(this), 500 ether);
        usdc.approve(address(duel), type(uint256).max);
        duel.joinDuel("1", 1, "NO", 500 ether);
        address other = duel.optionIndexToOptionToken("1", 1);
        assertTrue(other != address(0) && other != token, "option 1 has its own token");
        assertEq(IERC20View(other).balanceOf(address(this)), 500 ether, "option 1 stake");
        assertEq(duel.optionIndexToOptionToken("1", 0), token, "option 0 token unchanged");

        // Payout for option 0 is pro rata over both stakes (pot 4500 incl. the option-1 stake).
        duel.distribute(address(alice), address(bob));
        assertEq(duel.lastShareA(), 25e16, "alice 1/4");
        assertEq(duel.lastShareB(), 75e16, "bob 3/4");
        assertEq(usdc.balanceOf(address(alice)), 1125 ether, "alice 1/4 of 4500");
        assertEq(usdc.balanceOf(address(bob)), 3375 ether, "bob 3/4 of 4500");
    }
}

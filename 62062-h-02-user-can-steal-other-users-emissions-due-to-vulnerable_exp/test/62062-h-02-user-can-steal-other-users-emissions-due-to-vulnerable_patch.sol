// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): execute_claim credits
// minted LP shares to `from`, as Blend shipped in commit 77373e3. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/62062-h-02-user-can-steal-other-users-emissions-due-to-vulnerable.sol";

// Patch verification for finding 62062 (claim deposits shares to `to` without
// checkpointing that address). The control (the attack succeeds on the original
// code) is the PoC's own test,
// test/62062-h-02-user-can-steal-other-users-emissions-due-to-vulnerable_exp.sol.
//
// Run offline: forge test --offline -vv
contract BlendEmissionsStealPatchTest is Test {
    /// Same attack, patched Backstop: shares from userA's claim stay on userA, so
    /// addressC never holds 100e18 and the run reverts before the inflated claim.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 token = e.token();
        Backstop backstop = e.backstop();
        UserB userB = e.userB();
        AddressC addrC = e.addrC();

        vm.expectRevert(bytes("addrC shares"));
        e.run();

        assertEq(e.stolen(), 0, "no steal recorded");
        assertEq(e.claim2Steal(), 0, "inflated claim never ran");
        assertFalse(e.victimClaimFailed(), "victim path never reached");
        assertEq(token.balanceOf(address(e)), 0, "exploit holds no BLND");

        // Replay the same setup and claim without the PoC's addressC-share assert,
        // and show userB can still take the fair 100e18.
        backstop.setPool(200 ether, 200 ether);
        backstop.setUser(address(e.userA()), 100 ether);
        backstop.setUser(address(userB), 100 ether);
        backstop.setUser(address(addrC), 0);
        backstop.setEmissionIndex(2 ether);
        backstop.setUserEmis(address(e.userA()), 1 ether, 0);
        backstop.setUserEmis(address(userB), 1 ether, 0);
        token.mint(address(backstop), 200 ether);

        uint256 claim1 = backstop.execute_claim(address(e.userA()), address(addrC));
        assertEq(claim1, 100 ether, "userA fair claim");
        assertEq(backstop.userShares(address(addrC)), 0, "addressC got no shares");
        assertEq(backstop.userShares(address(e.userA())), 200 ether, "shares restaked on userA");
        assertEq(token.balanceOf(address(e)), 0, "no tokens paid to exploit");

        token.mint(address(backstop), 100 ether);
        vm.expectRevert(bytes("nothing"));
        backstop.claim_to_wallet(address(addrC), address(e));

        uint256 victim = backstop.claim_to_wallet(address(userB), address(userB));
        assertEq(victim, 100 ether, "userB fair claim");
        assertEq(token.balanceOf(address(userB)), 100 ether, "userB received emissions");
        console2.log("patched addressC shares", backstop.userShares(address(addrC)));
        console2.log("patched userB claimed", victim);
        console2.log("patched exploit BLND", token.balanceOf(address(e)));
    }

    /// Honest claim-to-self still restakes the accrued emissions as LP shares, and
    /// the other depositor can still claim the matching token amount.
    function test_patched_honestClaimRestakesAndVictimCanClaim() public {
        MockERC20 token = new MockERC20();
        Backstop backstop = new Backstop(token);
        UserA userA = new UserA();
        UserB userB = new UserB();

        backstop.setPool(200 ether, 200 ether);
        backstop.setUser(address(userA), 100 ether);
        backstop.setUser(address(userB), 100 ether);
        backstop.setEmissionIndex(2 ether);
        backstop.setUserEmis(address(userA), 1 ether, 0);
        backstop.setUserEmis(address(userB), 1 ether, 0);
        token.mint(address(backstop), 200 ether);

        uint256 claimed = backstop.execute_claim(address(userA), address(userA));
        assertEq(claimed, 100 ether, "userA accrual");
        assertEq(backstop.userShares(address(userA)), 200 ether, "shares restaked");
        assertTrue(backstop.hasEmisData(address(userA)), "userA still checkpointed");
        assertEq(token.balanceOf(address(backstop)), 100 ether, "inventory after restake");

        uint256 victim = backstop.claim_to_wallet(address(userB), address(userB));
        assertEq(victim, 100 ether, "userB accrual");
        assertEq(token.balanceOf(address(userB)), 100 ether, "userB paid");
        assertEq(token.balanceOf(address(backstop)), 0, "inventory paid out");
        console2.log("honest userA shares", backstop.userShares(address(userA)));
        console2.log("honest userB claimed", victim);
    }
}

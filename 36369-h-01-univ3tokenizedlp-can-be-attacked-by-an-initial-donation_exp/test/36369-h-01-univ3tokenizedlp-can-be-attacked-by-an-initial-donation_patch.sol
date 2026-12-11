// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.deposit and
// Vault.withdraw price shares with virtual shares (VIRTUAL_SHARES = 1e3) and one
// virtual asset, the defense Pashov recommends for H-01. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/36369-h-01-univ3tokenizedlp-can-be-attacked-by-an-initial-donation.sol";

// Patch verification for finding 36369 (UniV3TokenizedLp initial donation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/36369-h-01-univ3tokenizedlp-can-be-attacked-by-an-initial-donation_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding36369PatchTest is Test {
    /// Same attack, patched Vault: the 1 wei first deposit no longer mints a lone
    /// 1-wei share (it mints 1000), so run()'s own check reverts and nothing moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Weth weth = e.weth();
        Vault vault = e.vault();
        address victim = address(e.victim());

        vm.expectRevert(bytes("one share"));
        e.run();

        assertEq(weth.balanceOf(address(e)), 10 ether, "attacker keeps its 10 WETH, no profit");
        assertEq(weth.balanceOf(victim), 1 ether, "second depositor keeps its 1 WETH");
        assertEq(weth.balanceOf(address(vault)), 0, "vault holds nothing");
        assertEq(vault.totalSupply(), 0, "no shares minted");
        assertEq(e.profit(), 0, "profit stays 0");
    }

    /// The whole donation sequence, run step by step against the patched Vault (run()
    /// stops at its first check): the victim is minted shares and the attacker loses
    /// most of the donation to the virtual shares.
    function test_patched_donationNoLongerSteals() public {
        Weth weth = new Weth();
        Weth other = new Weth();
        Vault vault = new Vault(other, weth);
        Victim victim = new Victim();
        weth.mint(address(this), 10 ether);
        weth.mint(address(victim), 1 ether);
        weth.approve(address(vault), type(uint256).max);
        victim.approve(weth, address(vault), 0.5 ether);
        uint256 start = weth.balanceOf(address(this));

        uint256 attackerShares = vault.deposit(0, 1, address(this));
        weth.transfer(address(vault), 1 ether);
        victim.deposit(vault, 0.5 ether);
        uint256 victimShares = vault.balanceOf(address(victim));
        uint256 attackerOut = vault.withdraw(attackerShares, address(this));
        uint256 end = weth.balanceOf(address(this));
        vm.prank(address(victim));
        uint256 victimOut = vault.withdraw(victimShares, address(victim));

        emit log_named_uint("attacker shares for 1 wei", attackerShares);
        emit log_named_uint("victim shares for 0.5 WETH", victimShares);
        emit log_named_uint("attacker withdraws (wei)", attackerOut);
        emit log_named_uint("attacker loss (wei)", start - end);
        emit log_named_uint("victim withdraws (wei)", victimOut);

        assertEq(attackerShares, 1000, "1 wei mints 1000 shares");
        assertEq(victimShares, 999, "victim is minted shares, not 0");
        assertLt(end, start - 0.49 ether, "attacker loses about half the donation");
        assertGt(victimOut, 0.499 ether, "victim gets back almost all of its 0.5 WETH");
    }

    /// Honest users: deposits and withdrawals round-trip to the wei (rounding favors the vault).
    function test_patched_depositWithdrawRoundTrip() public {
        Weth weth = new Weth();
        Weth other = new Weth();
        Vault vault = new Vault(other, weth);
        Victim alice = new Victim();
        Victim bob = new Victim();
        weth.mint(address(alice), 1 ether);
        weth.mint(address(bob), 2 ether);
        alice.approve(weth, address(vault), 1 ether);
        bob.approve(weth, address(vault), 2 ether);

        alice.deposit(vault, 1 ether);
        bob.deposit(vault, 2 ether);
        uint256 aliceShares = vault.balanceOf(address(alice));
        uint256 bobShares = vault.balanceOf(address(bob));
        assertEq(aliceShares, 1 ether * 1000, "first deposit: 1000 shares per wei");
        assertApproxEqAbs(bobShares, 2 * aliceShares, 2000, "second deposit at the same price");

        vm.prank(address(alice));
        uint256 aliceOut = vault.withdraw(aliceShares, address(alice));
        vm.prank(address(bob));
        uint256 bobOut = vault.withdraw(bobShares, address(bob));
        emit log_named_uint("alice out (wei)", aliceOut);
        emit log_named_uint("bob out (wei)", bobOut);

        assertApproxEqAbs(aliceOut, 1 ether, 2, "alice gets her 1 WETH back");
        assertApproxEqAbs(bobOut, 2 ether, 2, "bob gets his 2 WETH back");
        assertLe(aliceOut + bobOut, 3 ether, "never pays out more than deposited");
        assertEq(vault.totalSupply(), 0, "all shares burned");
    }
}

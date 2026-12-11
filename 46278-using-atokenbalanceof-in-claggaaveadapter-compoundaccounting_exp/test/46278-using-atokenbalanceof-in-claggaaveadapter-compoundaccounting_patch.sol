// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ClaggVault.deposit() adds
// 1e4 dead shares to totalSupply on the first deposit, the fix Clave shipped (commit
// cc4ff057, verified by Cantina). Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/46278-using-atokenbalanceof-in-claggaaveadapter-compoundaccounting.sol";

// Patch verification for finding 46278 (aToken donation inflates the Clagg vault).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/46278-using-atokenbalanceof-in-claggaaveadapter-compoundaccounting_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46278PatchTest is Test {
    /// Same attack, patched vault: the victim's deposit mints 1000 shares, so the PoC's
    /// own check `sharesOf(victim) == 0` fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        AToken token = e.token();
        ClaggVault vault = e.vault();
        address attacker = address(e.attacker());
        address victim = address(e.victim());

        vm.expectRevert(bytes("victim shares"));
        e.run();

        // Nothing moved: the victim keeps its 10 aASSET, the attacker gains nothing.
        assertEq(token.balanceOf(victim), 10 ether, "victim keeps 10 aASSET");
        assertEq(token.balanceOf(attacker), 100 ether + 1, "attacker unchanged");
        assertEq(token.balanceOf(address(vault)), 0, "vault empty");
        assertEq(vault.sharesOf(victim), 0, "no shares booked");
    }

    /// The same attack steps without the PoC's final checks: the attack completes, but
    /// the donation now accrues to the dead shares. The victim mints 1000 shares worth
    /// ~9.999 aASSET and the attacker's 1 share returns ~0.01 of its 100 aASSET donation.
    function test_patched_donationLosesAndVictimKeepsValue() public {
        Exploit e = new Exploit();
        AToken token = e.token();
        ClaggVault vault = e.vault();
        Attacker attacker = e.attacker();
        Victim victim = e.victim();

        attacker.attack(vault, token, victim);

        assertEq(vault.sharesOf(address(victim)), 1000, "victim minted 1000 shares");
        uint256 attackerEnd = token.balanceOf(address(attacker));
        assertEq(attackerEnd, 9999090991728024, "attacker's 1 share returns ~0.01 aASSET");
        assertLt(attackerEnd, 100 ether + 1, "attacker loses the donation");

        vm.prank(address(victim));
        uint256 out = vault.withdraw(1000);
        assertEq(out, 9999090991728024725, "victim withdraws ~9.999 aASSET");
        assertEq(token.balanceOf(address(victim)), out);
        emit log_named_decimal_uint("attacker end balance (of 100 + 1 wei)", attackerEnd, 18);
        emit log_named_decimal_uint("victim withdraws (of 10 deposited)", out, 18);
    }

    /// Honest deposits and withdrawals still work: shares are proportional and the first
    /// depositor's only cost is the 1e4 wei-scale slice held by the dead shares.
    function test_patched_depositWithdrawStillWork() public {
        AToken token = new AToken();
        ClaggVault vault = new ClaggVault(token);
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        token.mint(alice, 10 ether);
        token.mint(bob, 5 ether);

        vm.prank(alice);
        uint256 aliceShares = vault.deposit(10 ether);
        assertEq(aliceShares, 10 ether, "first deposit 1:1");
        (uint256 liq, uint256 supply) = vault.poolInfo();
        assertEq(liq, 10 ether);
        assertEq(supply, 10 ether + 1e4, "dead shares added once");

        vm.prank(bob);
        uint256 bobShares = vault.deposit(5 ether);
        assertApproxEqAbs(bobShares, 5 ether, 1e4, "second deposit proportional");

        // compound with no donation leaves totalLiquidity unchanged
        vault.compound();
        (liq,) = vault.poolInfo();
        assertEq(liq, 15 ether);

        vm.prank(alice);
        uint256 aliceOut = vault.withdraw(aliceShares);
        vm.prank(bob);
        uint256 bobOut = vault.withdraw(bobShares);
        assertApproxEqAbs(aliceOut, 10 ether, 1e4, "alice gets her deposit back");
        assertApproxEqAbs(bobOut, 5 ether, 1e4, "bob gets his deposit back");
        assertLe(aliceOut, 10 ether);
        assertLe(bobOut, 5 ether);
        (, supply) = vault.poolInfo();
        assertEq(supply, 1e4, "only the dead shares remain");
    }
}

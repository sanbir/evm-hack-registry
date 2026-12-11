// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.transferPlayerRewards
// sends the 80 USDT burn fee to the burner before the winner check, as Pashov's H-01
// recommendation asks, so the burner is paid on losing and winning settlements alike.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/38015-h-01-fees-are-not-burnt-on-losing-games-pashov-audit-group-n.sol";

// Patch verification for finding 38015 (Dumont: fees are not burnt on losing games).
// The control (a losing bet pays the burner 0 on the original code) is the PoC's own test,
// test/38015-h-01-fees-are-not-burnt-on-losing-games-pashov-audit-group-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding38015PatchTest is Test {
    /// Same run, patched vault: the losing settlement now funds the burner with 80 USDT,
    /// so the exploit's check that the burner received nothing fails and the run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockToken usdt = e.usdt();
        MockToken mont = e.mont();
        Burner burner = e.burner();
        Vault vault = e.vault();

        vm.expectRevert(bytes("burner received nothing"));
        e.run();

        // The run was rolled back as a whole.
        assertEq(usdt.balanceOf(address(burner)), 0, "rolled back: burner");
        assertEq(usdt.balanceOf(address(vault)), 1000e6, "rolled back: vault");
        assertEq(mont.balanceOf(address(e)), 0, "rolled back: MONT");

        // The same losing settlement, from the same state, outside the exploit's checks:
        // the burner gets its 80 USDT even though the player lost.
        vault.transferPlayerRewards(false, 0, address(e));
        assertEq(vault.pendingBurn(), 80e6, "80 USDT owed");
        assertEq(usdt.balanceOf(address(burner)), 80e6, "losing bet funds the burner");
        assertEq(usdt.balanceOf(address(vault)), 920e6, "the fee left the vault");
        assertEq(usdt.balanceOf(address(e)), 0, "a losing player is paid no USDT");
        assertEq(mont.balanceOf(address(e)), 100 ether, "MONT reward still paid");
        assertFalse(vault.winnerBranchTaken(), "loss did not take the winner branch");
        console2.log("patched losing settlement, burner USDT");
        console2.log(usdt.balanceOf(address(burner)));
    }

    /// A winning settlement still pays the player and funds the burner exactly once
    /// (the transfer moved out of the branch, it was not duplicated).
    function test_patched_winningBetPaysPlayerAndBurnerOnce() public {
        MockToken usdt = new MockToken();
        MockToken mont = new MockToken();
        Burner burner = new Burner();
        Vault vault = new Vault(usdt, mont, burner);
        usdt.mint(address(vault), 1000e6);

        vault.transferPlayerRewards(true, 100e6, address(this));

        assertEq(usdt.balanceOf(address(this)), 100e6, "winner paid");
        assertEq(usdt.balanceOf(address(burner)), 80e6, "burner paid once, not 160");
        assertEq(usdt.balanceOf(address(vault)), 820e6, "vault keeps the rest");
        assertEq(mont.balanceOf(address(this)), 100 ether, "MONT reward");
        assertTrue(vault.winnerBranchTaken(), "winner branch taken");
    }
}

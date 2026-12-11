// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PenguinManager's
// checkCanGetExtraPenguin compares maxAlivePenguins with aliveCount[owner] instead of
// owned[owner].length, as the Shieldify recommendation asks. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/57908-h-02-user-can-be-permanently-denied-from-purchasing-new-peng.sol";

// Patch verification for finding 57908 (dead penguins count toward the alive cap).
// The control (the third buy is refused on the original code) is the PoC's own test,
// test/57908-h-02-user-can-be-permanently-denied-from-purchasing-new-peng_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding57908PatchTest is Test {
    /// Same run, patched manager: after one of two penguins dies the replacement buy
    /// succeeds, so the exploit's check that it was refused fails and the run reverts.
    /// The same state, rebuilt by hand, shows the 100 PENG being spent.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        PengToken peng = e.peng();
        PenguinManager manager = e.manager();

        vm.expectRevert(bytes("third buy reverted"));
        e.run();

        // Rolled back: nothing bought, nothing paid.
        assertEq(peng.balanceOf(address(this)), 0, "no PENG returned to the caller");
        assertEq(peng.balanceOf(address(manager)), 0, "manager holds nothing");
        assertEq(manager.ownedCount(address(e)), 0, "no penguins");

        // The exploit's sequence against the patched manager: two buys, one death,
        // and the replacement buy now spends the last 100 PENG.
        address player = makeAddr("player");
        peng.mint(player, 300e18);
        vm.startPrank(player);
        peng.approve(address(manager), type(uint256).max);
        manager.buyPenguin(player);
        manager.buyPenguin(player);
        manager.killPenguin(player);
        assertEq(manager.aliveCount(player), 1, "one alive");
        assertEq(manager.ownedCount(player), 2, "two ever owned");
        assertEq(peng.balanceOf(player), 100e18, "100 left before the third buy");
        manager.buyPenguin(player);
        vm.stopPrank();

        assertEq(manager.aliveCount(player), 2, "two alive after the replacement");
        assertEq(manager.ownedCount(player), 3, "three ever owned");
        assertEq(peng.balanceOf(player), 0, "the last 100 PENG was spent");
        assertEq(peng.balanceOf(address(manager)), 300e18, "manager received 300");
        console2.log("patched: alive after replacement buy", manager.aliveCount(player));
    }

    /// The cap still holds: with maxAlivePenguins living penguins a buy reverts, and a
    /// player whose penguins have all died can buy back up to the cap.
    function test_patched_aliveCapStillEnforced() public {
        PengToken peng = new PengToken();
        PenguinManager manager = new PenguinManager(peng, 2);
        peng.mint(address(this), 500e18);
        peng.approve(address(manager), type(uint256).max);

        manager.buyPenguin(address(this));
        manager.buyPenguin(address(this));
        vm.expectRevert(bytes("MaximumPenguinsAcquired"));
        manager.buyPenguin(address(this));
        assertEq(peng.balanceOf(address(this)), 300e18, "refused buy spent nothing");

        manager.killPenguin(address(this));
        manager.killPenguin(address(this));
        assertEq(manager.aliveCount(address(this)), 0, "none alive");

        manager.buyPenguin(address(this));
        manager.buyPenguin(address(this));
        assertEq(manager.aliveCount(address(this)), 2, "back at the cap");
        assertEq(manager.ownedCount(address(this)), 4, "four ever owned");
        vm.expectRevert(bytes("MaximumPenguinsAcquired"));
        manager.buyPenguin(address(this));
        assertEq(peng.balanceOf(address(this)), 100e18, "four buys at 100 each");
    }
}

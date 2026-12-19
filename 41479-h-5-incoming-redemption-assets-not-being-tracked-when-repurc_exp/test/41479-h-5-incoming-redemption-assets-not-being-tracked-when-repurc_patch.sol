// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Psm.repurchase calls
// lockFrom, so the incoming RA is added to locked. Everything else is the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/41479-h-5-incoming-redemption-assets-not-being-tracked-when-repurc.sol";

// Patch verification for finding 41479 (repurchase does not track incoming RA).
// The control (the 1000 RA sticks on the original code) is the PoC's own test,
// test/41479-h-5-incoming-redemption-assets-not-being-tracked-when-repurc_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding41479PatchTest is Test {
    /// Same run, patched PSM: repurchase locks the 1000 RA, the archive is not 0,
    /// and the exploit's own check reverts. Nothing stays stuck in the PSM.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token ra = e.ra();
        Psm psm = e.psm();
        assertEq(ra.balanceOf(address(e)), 1000 ether, "seed");
        assertEq(ra.balanceOf(address(psm)), 0, "psm starts empty");
        assertEq(psm.archivedRa(), 0, "archive starts empty");
        assertEq(psm.locked(), 0, "locked starts empty");

        vm.expectRevert(bytes("archive missed the repurchase"));
        e.run();

        assertEq(ra.balanceOf(address(psm)), 0, "nothing stuck");
        assertEq(ra.balanceOf(address(e)), 1000 ether, "ra still with caller");
        assertEq(psm.archivedRa(), 0, "archive rolled back");
        assertEq(psm.locked(), 0, "locked rolled back");
        assertEq(e.ct().balanceOf(address(e)), 0, "ct mint rolled back");
        assertEq(e.ctPaid(), 0, "no payout recorded");
        assertEq(e.stuck(), 0, "stuck not recorded");
        console2.log("patched run reverted; psm RA");
        console2.log(ra.balanceOf(address(psm)));
        console2.log("caller RA");
        console2.log(ra.balanceOf(address(e)));
    }

    /// Honest repurchase: after a DS plus PA redeem has cleared locked, repurchase
    /// locks the RA again, expiry archives it, and the CT holder is paid in full.
    function test_patched_repurchaseLocksRaForCtRedemption() public {
        Token ra = new Token("RA");
        Token pa = new Token("PA");
        Token ct = new Token("CT");
        Token ds = new Token("DS");
        Psm psm = new Psm(ra, pa, ct, ds);
        ra.mint(address(this), 1000 ether);
        pa.mint(address(this), 1000 ether);
        ra.approve(address(psm), type(uint256).max);
        pa.approve(address(psm), type(uint256).max);

        psm.deposit(1000 ether);
        assertEq(psm.locked(), 1000 ether, "deposit locked");
        assertEq(ct.balanceOf(address(this)), 1000 ether, "ct minted");
        assertEq(ds.balanceOf(address(this)), 1000 ether, "ds minted");
        assertEq(ra.balanceOf(address(psm)), 1000 ether, "ra deposited");

        psm.redeemWithDsPa(1000 ether);
        assertEq(psm.locked(), 0, "redeem unlocked");
        assertEq(ra.balanceOf(address(this)), 1000 ether, "ra returned");
        assertEq(ra.balanceOf(address(psm)), 0, "psm empty of ra");
        assertEq(ct.balanceOf(address(this)), 1000 ether, "ct still held");
        assertEq(ds.balanceOf(address(this)), 0, "ds burned");

        psm.repurchase(1000 ether);
        assertEq(psm.locked(), 1000 ether, "repurchase locked");
        assertEq(ra.balanceOf(address(psm)), 1000 ether, "ra pulled");
        assertEq(ra.balanceOf(address(this)), 0, "caller spent ra");
        assertEq(pa.balanceOf(address(this)), 1000 ether, "pa returned");
        assertEq(ds.balanceOf(address(this)), 1000 ether, "ds minted again");

        psm.separateLiquidity();
        assertEq(psm.archivedRa(), 1000 ether, "archived");
        assertEq(psm.locked(), 0, "locked moved to archive");

        uint256 paid = psm.redeemWithCt(1000 ether);
        assertEq(paid, 1000 ether, "ct paid");
        assertEq(ra.balanceOf(address(this)), 1000 ether, "holder received ra");
        assertEq(ra.balanceOf(address(psm)), 0, "nothing stuck");
        assertEq(ct.balanceOf(address(this)), 0, "ct burned");
        console2.log("patched ct payout");
        console2.log(paid);
        console2.log("archived RA");
        console2.log(psm.archivedRa());
    }
}

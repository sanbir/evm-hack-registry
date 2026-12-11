// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): AMM.handle_swap_pt_for_sy()
// compares syOut with totalSupplySy - syLocked - MINIMUM_LIQUIDITY, the check FIVA shipped
// for TOB-FIVA-8 (PR #136). Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the swap it runs.
import {Exploit, Mini, AMM} from "../patch/src/test/57088-an-incorrect-balance-check-for-the-pt-to-sy-swap-can-lead-to.sol";

// Patch verification for finding 57088 (PT-to-SY balance check ignores syLocked).
// The control (the swap takes 200 PT and pays 0 SY on the original code) is the PoC's own
// test, test/57088-an-incorrect-balance-check-for-the-pt-to-sy-swap-can-lead-to_exp.sol.
//
// Run: forge test --offline -vv
contract Finding57088PatchTest is Test {
    /// Same swap, patched AMM: 200 SY is more than the 99 SY that can be paid out
    /// (1000 total - 900 locked - 1 minimum liquidity), so the swap is rejected before
    /// the PT is pulled. The user keeps the 200 PT.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        AMM amm = e.amm();
        assertEq(e.availableSy(), 100 ether, "setup: only 100 SY is unlocked");
        assertEq(e.quoted(), 0, "swap rejected");
        assertEq(e.ptTaken(), 0, "pool took no PT");
        assertEq(e.ptLeftOnUser(), 200 ether, "user keeps the 200 PT");
        assertEq(e.syReceived(), 0, "no SY paid from the locked reserve");
        assertEq(amm.totalSupplyPt(), 0, "no PT booked by the pool");
        assertEq(amm.totalSupplySy(), 1_000 ether, "SY accounting unchanged");
        assertEq(e.sy().balanceOf(address(amm)), 1_000 ether, "pool SY balance unchanged");
    }

    /// The swap still works for an amount the unlocked SY can cover, and the new bound is
    /// exact: 99 SY (100 unlocked - 1 minimum liquidity) passes, 100 SY is rejected.
    function test_patched_swapWithinUnlockedSyStillWorks() public {
        Mini sy = new Mini("SY", "SY");
        Mini pt = new Mini("PT", "PT");
        AMM amm = new AMM(sy, pt);
        sy.mint(address(this), 1_000 ether);
        pt.mint(address(this), 200 ether);
        sy.approve(address(amm), 1_000 ether);
        pt.approve(address(amm), 200 ether);
        amm.seed(1_000 ether, 900 ether);

        // 100 SY > 99 SY payable: rejected before the pull.
        assertEq(amm.handle_swap_pt_for_sy(100 ether, 1 ether), 0, "100 rejected");
        assertEq(pt.balanceOf(address(this)), 200 ether, "no PT pulled on reject");

        // 50 SY fits in the unlocked balance: paid in full.
        assertEq(amm.handle_swap_pt_for_sy(50 ether, 1 ether), 50 ether, "50 swapped");
        assertEq(sy.balanceOf(address(this)), 50 ether, "user received 50 SY");
        assertEq(pt.balanceOf(address(amm)), 50 ether, "pool received 50 PT");
        assertEq(amm.totalSupplySy(), 950 ether, "SY accounting updated");

        // Now 950 - 900 - 1 = 49 SY is payable: exactly 49 passes.
        assertEq(amm.handle_swap_pt_for_sy(49 ether, 1 ether), 49 ether, "boundary 49 swapped");
        assertEq(sy.balanceOf(address(this)), 99 ether, "user received 99 SY in total");
        assertEq(pt.balanceOf(address(this)), 101 ether, "user spent 99 PT");
    }

    /// With nothing locked the bound is the same as before the fix (total - minimum liquidity).
    function test_patched_unlockedPoolSwapsAsBefore() public {
        Mini sy = new Mini("SY", "SY");
        Mini pt = new Mini("PT", "PT");
        AMM amm = new AMM(sy, pt);
        sy.mint(address(this), 1_000 ether);
        pt.mint(address(this), 200 ether);
        sy.approve(address(amm), 1_000 ether);
        pt.approve(address(amm), 200 ether);
        amm.seed(1_000 ether, 0);

        assertEq(amm.handle_swap_pt_for_sy(200 ether, 1 ether), 200 ether, "200 swapped");
        assertEq(sy.balanceOf(address(this)), 200 ether, "user received 200 SY");
        assertEq(pt.balanceOf(address(this)), 0, "user spent 200 PT");
    }
}

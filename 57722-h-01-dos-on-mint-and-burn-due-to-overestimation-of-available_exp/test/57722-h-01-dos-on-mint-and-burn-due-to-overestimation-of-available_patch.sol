// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff):
//  - Burve.collectAndCalcCompound keeps one wei of each token per range out of the
//    balance it sizes the compound from, the fix Burve shipped (commit 61419ff);
//  - Burve._compound charges what minting the liquidity costs (per range, rounded up)
//    instead of 1 wei per unit of liquidity, so honest fee compounding can succeed.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/57722-h-01-dos-on-mint-and-burn-due-to-overestimation-of-available.sol";

// Patch verification for finding 57722 (Burve mint/burn DoS from an overestimated compound).
// The control (the DoS happens on the original code) is the PoC's own test,
// test/57722-h-01-dos-on-mint-and-burn-due-to-overestimation-of-available_exp.sol.
//
// Run offline: forge test --offline -vv
contract CompoundOverestimatePatchTest is Test {
    /// Same run, patched Burve: 1 wei of dust no longer sizes a compound (14 -> 0), so the
    /// run's check that it got the overestimate fails. Replaying the run's steps by hand
    /// shows the harm is gone: after the 1 wei donation both burn and mint go through.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Burve burve = e.burve();
        MockERC20 t0 = e.token0();
        MockERC20 t1 = e.token1();

        vm.expectRevert(bytes("overestimate 14"));
        e.run();
        assertEq(burve.totalShares(), 0, "run rolled back");

        // The run's steps, one by one, against the same patched Burve (2 ranges).
        uint256 shares = 2 ether;
        t0.mint(address(this), shares + 1 ether + 2);
        t1.mint(address(this), shares + 1 ether + 2);
        t0.approve(address(burve), type(uint256).max);
        t1.approve(address(burve), type(uint256).max);

        burve.mint(address(this), shares);
        assertEq(burve.balanceOf(address(this)), shares, "minted");

        t0.transfer(address(burve), 1); // the attacker's 1 wei dust
        t1.transfer(address(burve), 1);
        assertEq(burve.residual0(), 1, "dust present");
        assertEq(burve.collectAndCalcCompound(), 0, "dust no longer counts as mintable liquidity");

        uint256 before0 = t0.balanceOf(address(this));
        uint256 before1 = t1.balanceOf(address(this));
        burve.burn(shares / 2); // reverted with STF on the original code
        assertEq(t0.balanceOf(address(this)) - before0, 1 ether, "burn paid token0");
        assertEq(t1.balanceOf(address(this)) - before1, 1 ether, "burn paid token1");

        burve.mint(address(this), 1 ether); // reverted with STF on the original code
        assertEq(burve.balanceOf(address(this)), 2 ether, "1 + 1 ether of shares");
        assertEq(burve.totalShares(), 2 ether, "total shares");
        assertEq(burve.residual0(), 1, "dust stays idle, nothing compounded");
        console2.log("patched: compound liq with 1 wei dust", burve.compoundedLiq());
    }

    /// Fees that are worth compounding still get compounded, and mint/burn keep working.
    function test_patched_compoundsFeesAndMintBurnStillWork() public {
        MockERC20 t0 = new MockERC20("T0", "T0");
        MockERC20 t1 = new MockERC20("T1", "T1");
        Burve burve = new Burve(t0, t1, 2);
        t0.mint(address(this), 10 ether);
        t1.mint(address(this), 10 ether);
        t0.approve(address(burve), type(uint256).max);
        t1.approve(address(burve), type(uint256).max);

        burve.mint(address(this), 2 ether);
        t0.transfer(address(burve), 1e15); // accrued fees
        t1.transfer(address(burve), 1e15);

        uint256 liq = burve.collectAndCalcCompound();
        assertGt(liq, 0, "fees are compoundable");

        burve.mint(address(this), 1 ether); // compounds the fees first
        assertEq(burve.compoundedLiq(), liq, "compounded the computed liquidity");
        assertLe(burve.residual0(), 2, "at most 1 wei per range left idle");
        assertEq(burve.deployed0(), 3 ether + 1e15 - burve.residual0(), "fees deployed");

        uint256 before0 = t0.balanceOf(address(this));
        burve.burn(3 ether);
        assertEq(t0.balanceOf(address(this)) - before0, 3 ether, "burn paid token0");
        assertEq(burve.totalShares(), 0, "all shares burned");
        console2.log("patched: compounded liq from 1e15 fees", liq);
    }

    /// For any residual and any number of ranges, the sized compound never needs more
    /// than the contract holds, so mint never reverts with STF.
    function test_patched_compoundNeverOverdraws(uint256 r0, uint256 r1, uint256 ranges) public {
        r0 = bound(r0, 0, 1e36);
        r1 = bound(r1, 0, 1e36);
        ranges = bound(ranges, 1, 8);
        MockERC20 t0 = new MockERC20("T0", "T0");
        MockERC20 t1 = new MockERC20("T1", "T1");
        Burve burve = new Burve(t0, t1, ranges);
        t0.mint(address(burve), r0);
        t1.mint(address(burve), r1);
        t0.mint(address(this), 1 ether);
        t1.mint(address(this), 1 ether);
        t0.approve(address(burve), type(uint256).max);
        t1.approve(address(burve), type(uint256).max);

        burve.mint(address(this), 1 ether);
        assertEq(burve.balanceOf(address(this)), 1 ether, "mint went through");
        assertLe(burve.deployed0(), t0.balanceOf(address(burve)), "never deployed more than held");
    }
}

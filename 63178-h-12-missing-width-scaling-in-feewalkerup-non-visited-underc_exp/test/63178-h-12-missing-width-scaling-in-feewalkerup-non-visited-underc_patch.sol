// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FeeWalker.up's non-visited
// path multiplies the compounding quantity by the node width, the fix Ammplify shipped in
// commit 0aa5fe3. Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the run it performs.
import "../patch/src/test/63178-h-12-missing-width-scaling-in-feewalkerup-non-visited-underc.sol";

// Patch verification for finding 63178 (H-12, missing width scaling in FeeWalker.up).
// The control (the maker is under-credited on the original code) is the PoC's own test,
// test/63178-h-12-missing-width-scaling-in-feewalkerup-non-visited-underc_exp.sol.
//
// Run offline: forge test --offline -vv
contract MissingWidthScalingPatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant MAKER = 0x1111111111111111111111111111111111111111;
    uint256 internal constant WIDTH = 8;

    /// Same run, patched walker: the non-visited path credits the full width-scaled
    /// 8 ether, so the run's check that the maker got only 1/width fails and nothing
    /// is stranded or marked as lost.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniToken feeToken = e.feeToken();
        MiniToken marker = MiniToken(e.markerAddr());

        vm.expectRevert(bytes("not 1/width under-credit"));
        e.run();

        // The run was rolled back: no LOST-FEE marked, nothing stranded, nothing under-paid.
        assertEq(marker.balanceOf(SINK), 0, "no lost fee marked");
        assertEq(feeToken.balanceOf(address(e)), 0, "nothing stranded in the pool");
        assertEq(e.shortfall(), 0, "no shortfall recorded");

        // The same node and rates the exploit uses: the patched walker now credits
        // exactly what the width-scaled reference (FeeWalkerFixed) credits.
        uint256 rateX128 = uint256(1e15) * (uint256(1) << 128);
        Node memory node;
        node.liq = Liq({mLiq: 1200, ncLiq: 200}); // compounding base = 1000
        Node memory patched = e.feeWalker().up(node, WIDTH, 0, 0, rateX128, rateX128, 0);
        Node memory reference_ = e.feeWalkerFixed().up(node, WIDTH, 0, 0, rateX128, rateX128, 0);
        assertEq(patched.fees.xCFees, 8 ether, "x: full width-scaled credit");
        assertEq(patched.fees.yCFees, 8 ether, "y: full width-scaled credit");
        assertEq(patched.fees.xCFees, reference_.fees.xCFees, "matches the visited-path formula");
        console2.log("patched xCFees (wei)");
        console2.log(patched.fees.xCFees);
    }

    /// The patched walker still accrues correctly: the per-liquidity accumulators are
    /// unchanged, width 1 credits exactly what the old code did, the credit scales
    /// linearly with width, only the compounding part (mLiq - ncLiq) earns, and repeated
    /// walks add up.
    function test_patched_feeAccrualScalesWithWidth() public {
        FeeWalker w = new FeeWalker();
        uint256 rateX128 = uint256(1e15) * (uint256(1) << 128);
        uint256 takerX = 3 << 128;
        uint256 takerY = 5 << 128;

        Node memory node;
        node.liq = Liq({mLiq: 1200, ncLiq: 200});

        // Width 1: identical to the unscaled formula (1000 * 1e15 = 1 ether).
        Node memory w1 = w.up(node, 1, takerX, takerY, rateX128, rateX128, 0);
        assertEq(w1.fees.xCFees, 1 ether, "width 1 credit");
        assertEq(w1.fees.takerXFeesPerLiqX128, takerX, "taker X rate accrued");
        assertEq(w1.fees.takerYFeesPerLiqX128, takerY, "taker Y rate accrued");
        assertEq(w1.fees.makerXFeesPerLiqX128, rateX128, "maker X rate accrued");
        assertEq(w1.fees.makerYFeesPerLiqX128, rateX128, "maker Y rate accrued");

        // Linear in width.
        assertEq(w.up(node, 2, 0, 0, rateX128, rateX128, 0).fees.xCFees, 2 ether, "width 2");
        assertEq(w.up(node, 8, 0, 0, rateX128, rateX128, 0).fees.xCFees, 8 ether, "width 8");
        assertEq(w.up(node, 64, 0, 0, rateX128, rateX128, 0).fees.yCFees, 64 ether, "width 64");

        // A node with only non-compounding makers earns no compounding fees.
        Node memory ncOnly;
        ncOnly.liq = Liq({mLiq: 500, ncLiq: 500});
        assertEq(w.up(ncOnly, 8, 0, 0, rateX128, rateX128, 0).fees.xCFees, 0, "no compounding liq");

        // Two walks over the same width-8 node accumulate: 8 + 8 = 16 ether.
        Node memory once = w.up(node, 8, 0, 0, rateX128, rateX128, 0);
        Node memory twice = w.up(once, 8, 0, 0, rateX128, rateX128, 0);
        assertEq(twice.fees.xCFees, 16 ether, "accumulates across walks");
        assertEq(twice.fees.makerXFeesPerLiqX128, 2 * rateX128, "rate accumulates");
    }
}

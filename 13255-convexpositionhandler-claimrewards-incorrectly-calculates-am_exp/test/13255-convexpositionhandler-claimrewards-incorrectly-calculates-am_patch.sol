// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BuggyHandler.claimRewards
// divides the ETH-scaled yield by currentSharePrice instead of NORMALIZATION_FACTOR (1e18),
// the change Brahma shipped in its ConvexPositionHandler._claimRewards. Everything else
// is byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/13255-convexpositionhandler-claimrewards-incorrectly-calculates-am.sol";

// Patch verification for finding 13255 (ConvexPositionHandler._claimRewards unstakes
// yieldEarned / 1e18 LP). The control (the claim unstakes 10 LP on the original code) is
// the PoC's own test, test/13255-convexpositionhandler-claimrewards-incorrectly-calculates-am_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding13255PatchTest is Test {
    /// Same run, patched handler: the claim unstakes the fair 5 LP, so the exploit's check
    /// that 10 LP were paid out fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        LpToken lp = e.lp();
        BuggyHandler handler = e.buggy();
        assertEq(lp.balanceOf(address(handler)), 10 ether, "setup: 10 LP in the handler");

        vm.expectRevert(bytes("paid"));
        e.run();

        // Rolled back: no principal left the handler.
        assertEq(lp.balanceOf(e.sink()), 0, "sink got nothing");
        assertEq(lp.balanceOf(address(handler)), 10 ether, "handler keeps its 10 LP");

        // The same claim on the same state now pays the fair amount and keeps the principal.
        uint256 paid = handler.claimRewards();
        assertEq(paid, 5 ether, "fair yield: 1e18 * 10e18 / 2e18");
        assertEq(lp.balanceOf(e.sink()), 5 ether, "sink gets 5 LP");
        assertEq(lp.balanceOf(address(handler)), 5 ether, "5 LP of principal stays");
        // The LP left behind is worth the principal at the new price: 5 LP * 2 = 10 ETH,
        // what 10 LP were worth at the old price of 1.
        assertEq(lp.balanceOf(address(handler)) * handler.currentSharePrice() / 1e18, 10 ether, "principal value kept");
        console2.log("patched LP unstaked");
        console2.log(paid);
        console2.log("patched LP left");
        console2.log(lp.balanceOf(address(handler)));
    }

    /// The patched claim still pays the yield, and only the yield: the LP it unstakes is
    /// worth the price gain, the LP it keeps is worth the principal, and it agrees with the
    /// PoC's reference FixedHandler. No price gain, no claim.
    function test_patched_claimPaysExactlyTheYield() public {
        LpToken lp = new LpToken();
        address sink = address(new Sink());
        address refSink = address(new Sink());

        // Price 1.0 -> 1.5 on 10 LP: yield is 5 ETH = 3.333... LP at 1.5.
        BuggyHandler h = new BuggyHandler(address(lp), sink, 1e18, 1.5e18);
        FixedHandler ref = new FixedHandler(address(lp), refSink, 1e18, 1.5e18);
        lp.mint(address(h), 10 ether);
        lp.mint(address(ref), 10 ether);

        uint256 paid = h.claimRewards();
        assertEq(paid, uint256(5e36) / 1.5e18, "LP = ETH yield / share price");
        assertEq(paid, ref.claimRewards(), "same as the reference fixed handler");
        assertEq(lp.balanceOf(sink), paid, "sink receives the LP");
        assertEq(h.paid(), paid, "paid stored");
        // Value check (rounding down only): unstaked LP is worth at most the 5 ETH yield,
        // the kept LP is worth at least the 10 ETH principal.
        assertLe(paid * 1.5e18 / 1e18, 5 ether, "unstaked worth <= yield");
        assertGe(lp.balanceOf(address(h)) * 1.5e18 / 1e18, 10 ether - 1, "kept worth >= principal");

        // No price gain: nothing is unstaked.
        BuggyHandler flat = new BuggyHandler(address(lp), sink, 2e18, 2e18);
        lp.mint(address(flat), 10 ether);
        assertEq(flat.claimRewards(), 0, "no gain, no claim");
        assertEq(lp.balanceOf(address(flat)), 10 ether, "flat handler keeps everything");
    }
}

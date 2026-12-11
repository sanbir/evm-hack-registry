// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Collector.getExpectedExchange
// prices OP in alUSD (opToUsd / alUsdToUsd) instead of in USD (opToUsd / 1e8), as Alchemix
// did in v2-foundry commit f0e7530. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/32243-h-1-the-calculated-value-for-slippage-protection-in-the-prot.sol";

// Patch verification for finding 32243 (Alchemix OptimismRewardCollector slippage floor
// priced in USD instead of alUSD). The control (the swap fills 495 alUSD under the real
// floor on the original code) is the PoC's own test,
// test/32243-h-1-the-calculated-value-for-slippage-protection-in-the-prot_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding32243PatchTest is Test {
    /// Same run, patched collector: the expected exchange is 2500 alUSD and the floor 2475,
    /// so the run's check that it got the buggy 2000 fails and nothing moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        Collector collector = e.collector();
        Router router = e.router();

        vm.expectRevert(bytes("expected"));
        e.run();

        // The run was rolled back: the searcher kept nothing, no fill happened.
        assertEq(token.balanceOf(address(e)), 0, "searcher gets nothing");
        assertEq(token.balanceOf(address(collector)), 0, "no fill");
        assertEq(router.filled(), 0, "router untouched");

        // The same steps without the run's buggy-value checks: the floor the collector
        // hands the router is now the real 1% floor, so the fill leaves no gap to keep.
        token.mint(address(router), 2_500 ether);
        uint256 quotedMin = collector.minimumOut(address(token));
        uint256 intendedMin = collector.fairOut();
        uint256 filled = router.swap(address(collector), quotedMin);

        console2.log("patched expected", collector.expectedExchange());
        console2.log("patched quoted min", quotedMin);
        console2.log("intended min", intendedMin);
        console2.log("filled", filled);

        assertEq(collector.expectedExchange(), 2_500 ether, "expected priced in alUSD");
        assertEq(quotedMin, 2_475 ether, "floor is the real 1% floor");
        assertEq(quotedMin, intendedMin, "quoted floor == fair floor");
        assertEq(filled, 2_475 ether, "fill at 2475, not 1980");
        assertEq(token.balanceOf(address(collector)), 2_475 ether, "collector receives 2475");
        assertEq(intendedMin - filled, 0, "no shortfall left for the searcher");
    }

    /// The patched quote still behaves as a slippage floor should: it is the OP value in
    /// alUSD minus 1%, it equals the old USD quote when alUSD is at its $1 peg, it rises
    /// as alUSD trades lower, and a non-alUSD debt token leaves the quote untouched.
    function test_patched_minimumTracksAlUsdPrice() public {
        Asset alUsd = new Asset();
        Collector c = new Collector(address(alUsd));

        // alUSD at $0.80: 1000 OP * $2 / $0.80 = 2500 alUSD, floor 2475.
        assertEq(c.getExpectedExchange(address(alUsd)), 2_500 ether, "2500 at $0.80");
        assertEq(c.minimumOut(address(alUsd)), 2_475 ether, "floor 2475");
        assertEq(c.fairOut(), 2_475 ether, "matches the fair floor");

        // alUSD at its $1 peg (slot 2 = alUsdToUsd): the alUSD and USD quotes coincide.
        vm.store(address(c), bytes32(uint256(2)), bytes32(uint256(1e8)));
        assertEq(c.getExpectedExchange(address(alUsd)), 2_000 ether, "2000 at $1");
        assertEq(c.minimumOut(address(alUsd)), 1_980 ether, "floor 1980 at $1");

        // alUSD at $0.50: 4000 alUSD, floor 3960.
        vm.store(address(c), bytes32(uint256(2)), bytes32(uint256(5e7)));
        assertEq(c.minimumOut(address(alUsd)), 3_960 ether, "floor 3960 at $0.50");

        // Another debt token does not take the alUSD branch.
        Collector other = new Collector(address(alUsd));
        assertEq(other.getExpectedExchange(address(0xBEEF)), 0, "non-alUSD branch unchanged");

        // An honest swap at the patched floor fills it in full.
        Router r = new Router(alUsd);
        alUsd.mint(address(r), 2_500 ether);
        Collector fresh = new Collector(address(alUsd));
        uint256 out = r.swap(address(fresh), fresh.minimumOut(address(alUsd)));
        assertEq(out, 2_475 ether, "fill at the floor");
        assertEq(alUsd.balanceOf(address(fresh)), 2_475 ether, "collector paid");
    }
}

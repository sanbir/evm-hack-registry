// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BerabotRouter._executeV2Swap keeps
// a running `_amountIn`, quotes every hop with it and sets `_amountIn = amountOut` after each
// pair swap, as Shieldify's H-01 recommendation asks. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/45354-h-01-berabotrouter-calculation-for-paths-longer-than-two-is.sol";

// Patch verification for finding 45354 (BerabotRouter multi-hop reuses the first amountIn).
// The control (the user is paid dust on the original code) is the PoC's own test,
// test/45354-h-01-berabotrouter-calculation-for-paths-longer-than-two-is_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding45354PatchTest is Test {
    function _path(Erc20 a, Erc20 b, Erc20 c) internal pure returns (address[] memory path) {
        path = new address[](3);
        path[0] = address(a);
        path[1] = address(b);
        path[2] = address(c);
    }

    /// Same run, patched router: the swap pays the full chained quote, so the exploit's check
    /// that it received dust fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Erc20 weth = e.weth();
        Erc20 dai = e.dai();
        address pair1 = address(e.pair1());
        address pair2 = address(e.pair2());

        vm.expectRevert(bytes("dust out"));
        e.run();

        // Rolled back: the user still holds its 1 WETH, the first pair did not keep it.
        assertEq(weth.balanceOf(address(e)), 1 ether, "user keeps 1 WETH");
        assertEq(weth.balanceOf(pair1), 100 ether, "pair1 did not gain 1 WETH");
        assertEq(dai.balanceOf(address(e)), 0, "no dust paid");
        assertEq(dai.balanceOf(pair2), 200_000 ether, "pair2 DAI untouched");

        // The same swap, sent directly by an honest holder, now pays the fair quote.
        BerabotRouter router = e.router();
        address[] memory path = _path(weth, e.doge(), dai);
        uint256 fair = router.quote(1 ether, path);
        weth.mint(address(this), 1 ether);
        weth.approve(address(router), 1 ether);
        uint256 got = router.swapExactTokensForTokens(1 ether, path);
        assertEq(got, fair, "patched router pays the chained quote");
        assertGt(got, 1_000 ether, "not dust");
        assertEq(dai.balanceOf(address(this)), fair, "user holds the full DAI");
        console2.log("fair DAI", fair);
        console2.log("got DAI ", got);
    }

    /// Honest flows through the patched router: a single-hop swap pays exactly what it did
    /// before (hop 0 always used the right input), and the 3-token path matches the quote and
    /// the reference FixedRouter on identical fresh pools.
    function test_patched_multihopMatchesQuoteAndSingleHopUnchanged() public {
        // Single hop WETH -> DOGE.
        Exploit e1 = new Exploit();
        BerabotRouter r1 = e1.router();
        address[] memory hop = new address[](2);
        hop[0] = address(e1.weth());
        hop[1] = address(e1.doge());
        uint256 q1 = r1.quote(1 ether, hop);
        e1.weth().mint(address(this), 1 ether);
        e1.weth().approve(address(r1), 1 ether);
        uint256 out1 = r1.swapExactTokensForTokens(1 ether, hop);
        assertEq(out1, q1, "single hop = quote");
        // 1 WETH into 100 WETH / 200000 DOGE at 0.3% fee.
        assertEq(out1, (uint256(1 ether) * 997 * 200_000 ether) / (100 ether * 1000 + 1 ether * 997), "x*y=k out");
        assertEq(e1.doge().balanceOf(address(this)), out1, "DOGE received");

        // Three-token path: patched router vs reference FixedRouter on identical pools.
        Exploit e2 = new Exploit();
        Exploit e3 = new Exploit();
        address[] memory p2 = _path(e2.weth(), e2.doge(), e2.dai());
        address[] memory p3 = _path(e3.weth(), e3.doge(), e3.dai());
        uint256 fair = e2.router().quote(1 ether, p2);

        e2.weth().mint(address(this), 1 ether);
        e2.weth().approve(address(e2.router()), 1 ether);
        uint256 got = e2.router().swapExactTokensForTokens(1 ether, p2);

        FixedRouter ref = new FixedRouter(e3.router());
        e3.weth().mint(address(this), 1 ether);
        e3.weth().approve(address(ref), 1 ether);
        uint256 refGot = ref.swap(1 ether, p3);

        assertEq(got, fair, "3-hop = chained quote");
        assertEq(got, refGot, "same as reference router");
        assertEq(e2.dai().balanceOf(address(this)), got, "DAI received");
        assertEq(e2.dai().balanceOf(address(e2.router())), 0, "router keeps nothing");
        assertEq(e2.doge().balanceOf(address(e2.router())), 0, "no DOGE stuck in router");
    }
}

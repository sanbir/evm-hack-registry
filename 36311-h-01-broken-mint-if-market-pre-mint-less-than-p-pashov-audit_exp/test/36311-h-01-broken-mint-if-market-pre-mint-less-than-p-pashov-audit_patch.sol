// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): IPSeed.mint decodes the
// curve's free prefix p from the curve parameters and compares totalSupply + amount
// to p instead of the stored premint, as the Pashov report recommends. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/36311-h-01-broken-mint-if-market-pre-mint-less-than-p-pashov-audit.sol";

// Patch verification for finding 36311 (IPSeed.mint uses the stored premint, not p).
// The control (the free mint reverts on the original code) is the PoC's own test,
// test/36311-h-01-broken-mint-if-market-pre-mint-less-than-p-pashov-audit_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding36311PatchTest is Test {
    /// Same run, patched market: the 50-token mint inside p now succeeds, so the
    /// exploit's check that the free mint reverted fails and the run is rolled back.
    /// The harm (free tokens below p cannot be minted) no longer happens: the same
    /// market, spawned with the same premint 10 and p = 100, mints the 50 for 0 ETH.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        IPSeed market = e.market();
        FreePrefixCurve curve = e.curve();

        vm.expectRevert(bytes("free mint should revert"));
        e.run();

        // The run was rolled back: no market spawned, nothing minted to the exploit.
        assertEq(market.totalSupply(1), 0, "run rolled back");
        assertEq(market.balanceOf(1, address(e)), 0, "run rolled back");

        // The same state the run builds: premint 10 stored, curve p = 100.
        bytes32 params = bytes32(uint256(100 ether));
        assertEq(curve.getBuyPrice(0, 50 ether, params), 0, "50 is inside p");
        market.spawn(1, 10 ether, params);

        (uint256 gross, uint256 net) = market.mint(1, 50 ether);
        assertEq(gross, 0, "free");
        assertEq(net, 0, "free");
        assertEq(market.balanceOf(1, address(this)), 50 ether, "buyer received the 50 free tokens");
        assertEq(market.totalSupply(1), 50 ether, "supply is 50");
        console2.log("patched: tokens minted for 0 ETH");
        console2.log(market.balanceOf(1, address(this)));
    }

    /// The patched mint still prices and guards trades: the free prefix up to p mints
    /// for 0, a paid trade past p costs the curve price, underpaying reverts, a dust
    /// trade past p still hits TradeSizeOutOfRange, and a market with premint == p
    /// (the case the original code already handled) mints and prices as before.
    function test_patched_paidAndDustTradesStillGuarded() public {
        FreePrefixCurve curve = new FreePrefixCurve();
        IPSeed market = new IPSeed(curve);
        bytes32 params = bytes32(uint256(100 ether));
        market.spawn(1, 10 ether, params);

        // The whole free prefix, up to p, mints for 0.
        (uint256 g0,) = market.mint(1, 100 ether);
        assertEq(g0, 0, "free prefix up to p");
        assertEq(market.totalSupply(1), 100 ether, "supply at p");

        // The curve charges 1 ether of ETH per token wei past p (FreePrefixCurve).
        uint256 price5 = 5 ether * 1 ether;
        vm.deal(address(this), 10 * price5);

        // A paid trade past p must pay the curve price.
        vm.expectRevert(bytes("underpaid"));
        market.mint{value: price5 - 1}(1, 5 ether);

        (uint256 g1, uint256 n1) = market.mint{value: price5}(1, 5 ether);
        assertEq(g1, price5, "5 tokens past p cost the curve price");
        assertEq(n1, price5, "net");
        assertEq(market.balanceOf(1, address(this)), 105 ether, "buyer holds 105");
        assertEq(market.totalSupply(1), 105 ether, "supply 105");
        assertEq(address(market).balance, price5, "market received the payment");

        // A dust trade past p (below MINIMUM_TRADE_SIZE) is still rejected, even when paid.
        vm.expectRevert(IPSeed.TradeSizeOutOfRange.selector);
        market.mint{value: 0.5 ether * 1 ether}(1, 0.5 ether);

        // A market whose premint equals p behaves as before.
        market.spawn(2, 100 ether, params);
        (uint256 g2,) = market.mint(2, 100 ether);
        assertEq(g2, 0, "premint == p: free up to p");
        vm.expectRevert(bytes("underpaid"));
        market.mint(2, 1 ether);
        (uint256 g3,) = market.mint{value: 1 ether * 1 ether}(2, 1 ether);
        assertEq(g3, 1 ether * 1 ether, "premint == p: paid past p");
        assertEq(market.totalSupply(2), 101 ether, "supply 101");
    }
}

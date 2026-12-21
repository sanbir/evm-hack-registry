// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// Patched copy: cumulativeValue starts at preBalance[idx], and AssetLib.add no longer
// requires num == denom on the first deposit. Everything else matches the vulnerable file,
// including Exploit.run and its checks for the old 25e18 / 8e18 figures.
import "../patch/src/test/55209-c-02-incorrect-cumulativevalue-in-liqfacetaddliq-gives-less.sol";

// Patch verification for finding 55209 (LiqFacet.addLiq share denominator).
// The control (the shortfall happens on the original code) is the PoC's own test,
// test/55209-c-02-incorrect-cumulativevalue-in-liqfacetaddliq-gives-less_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding55209PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;
    address internal constant INITIAL_LP = address(0xBEEF);

    uint256 internal constant UNIT = 10 ether;
    uint256 internal constant PRE_SHARES = 100 ether;
    // mulDiv(10e18, 100e18, 30e18) — floor, the fair mint on the worked example.
    uint256 internal constant FAIR_SHARES = 33333333333333333333;
    // mulDiv(FAIR_SHARES, 40e18, 100e18 + FAIR_SHARES) — 1 wei short of the 10e18 deposit.
    uint256 internal constant FAIR_PAYOUT = 9999999999999999999;

    /// Same run, patched facet: the mint is no longer 25e18, so the exploit's own check
    /// reverts and the shortfall is not recorded.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("shares not the buggy 25e18"));
        e.run();

        assertEq(e.marker().balanceOf(SINK), 0, "no shortfall marked");
        assertEq(e.depositedByVictim(), 0, "deposit record rolled back");
        assertEq(e.victimShares(), 0, "no shares recorded");
        assertEq(e.withdrawnByVictim(), 0, "no withdrawal recorded");
        assertEq(e.shortfall(), 0, "shortfall rolled back");
        assertEq(e.token0().balanceOf(address(e.vuln())), 0, "facet holds no token0");
        assertEq(e.token1().balanceOf(address(e.vuln())), 0, "facet holds no token1");
        assertEq(e.token2().balanceOf(address(e.vuln())), 0, "facet holds no token2");
    }

    /// The worked example: 10e18 of each token, 100e18 existing shares, 1:1 prices.
    /// A 10e18 deposit mints the fair share amount and withdraws all but 1 wei.
    function test_patched_fairDepositWithdrawsAlmostAll() public {
        (LiqFacet facet, MiniToken token0, MiniToken token1, MiniToken token2) = _pool();
        ClosureId cid = ClosureId.wrap(1);

        token0.mint(address(this), UNIT);
        token1.mint(address(this), UNIT);
        token2.mint(address(this), UNIT);
        token0.approve(address(facet), type(uint256).max);
        token1.approve(address(facet), type(uint256).max);
        token2.approve(address(facet), type(uint256).max);
        facet.seedReserve(address(token0), UNIT);
        facet.seedReserve(address(token1), UNIT);
        facet.seedReserve(address(token2), UNIT);
        facet.seedShares(cid, INITIAL_LP, PRE_SHARES);

        token0.mint(address(this), UNIT);
        uint256 shares = facet.addLiq(address(token0), UNIT, address(this), cid);
        assertEq(shares, FAIR_SHARES, "fair shares");
        assertEq(facet.sharesOf(cid, address(this)), FAIR_SHARES, "credited");
        assertEq(facet.sharesOf(cid, INITIAL_LP), PRE_SHARES, "existing LP unchanged");

        uint256 payout = facet.removeLiq(address(token0), cid, shares, address(this));
        assertEq(payout, FAIR_PAYOUT, "withdrawal");
        assertEq(UNIT - payout, 1, "rounding dust of 1 wei, not 2e18");
        assertEq(token0.balanceOf(address(this)), FAIR_PAYOUT, "token0 returned");
        assertEq(facet.sharesOf(cid, address(this)), 0, "shares burned");
        assertEq(token0.balanceOf(address(facet)), (2 * UNIT) - FAIR_PAYOUT, "pool keeps the seeded token0 plus 1 wei");
        assertEq(token1.balanceOf(address(facet)), UNIT, "token1 untouched");
        assertEq(token2.balanceOf(address(facet)), UNIT, "token2 untouched");

        emit log_named_uint("fair shares", shares);
        emit log_named_uint("fair payout", payout);
    }

    /// An empty closure can still be opened: the first deposit mints `num` shares and
    /// a full withdrawal returns the deposit. The removed equality check used to reject
    /// this once the denominator no longer includes the deposit.
    function test_patched_firstDepositMintsTheDeposit() public {
        (LiqFacet facet, MiniToken token0,,) = _pool();
        ClosureId cid = ClosureId.wrap(1);

        token0.mint(address(this), UNIT);
        token0.approve(address(facet), type(uint256).max);

        uint256 shares = facet.addLiq(address(token0), UNIT, address(this), cid);
        assertEq(shares, UNIT, "first mint equals the deposit");
        assertEq(facet.sharesOf(cid, address(this)), UNIT, "credited");

        uint256 payout = facet.removeLiq(address(token0), cid, shares, address(this));
        assertEq(payout, UNIT, "full withdrawal");
        assertEq(token0.balanceOf(address(this)), UNIT, "deposit returned");
        assertEq(token0.balanceOf(address(facet)), 0, "pool empty");
        assertEq(facet.sharesOf(cid, address(this)), 0, "shares burned");
    }

    function _pool() internal returns (LiqFacet facet, MiniToken token0, MiniToken token1, MiniToken token2) {
        token0 = new MiniToken("Token0", "TK0");
        token1 = new MiniToken("Token1", "TK1");
        token2 = new MiniToken("Token2", "TK2");
        facet = new LiqFacet();
        address[] memory toks = new address[](3);
        toks[0] = address(token0);
        toks[1] = address(token1);
        toks[2] = address(token2);
        facet.initPool(toks, uint256(1) << 128);
    }
}

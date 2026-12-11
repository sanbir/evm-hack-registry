// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NapierPool reads
// tricrypto.get_virtual_price() when it loads the pool state, and PoolMath scales base LP
// into PT-units with mulWadUp(amount, virtualPrice * N_COINS) instead of a flat `* 3`,
// the fix Napier shipped in napierfi/v1-pool PR #159. Everything else, including the
// Exploit and the attack it runs, is byte-for-byte the vulnerable file.
import "../patch/src/test/30577-h-3-lp-tokens-always-valued-at-3-pts-sherlock-napier-git.sol";

// Patch verification for finding 30577 (Napier H-3, LP tokens always valued at 3 PT).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/30577-h-3-lp-tokens-always-valued-at-3-pts-sherlock-napier-git_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding30577PatchTest is Test {
    uint256 internal constant PT_EACH = 200e18;
    uint256 internal constant LP_SUPPLY = 100e18;
    uint256 internal constant POOL_LP = 20e18;
    uint256 internal constant BUY = 10e18;
    uint256 internal constant FAIR = 60e18;

    /// Same Exploit, same calls, patched pool: the quote for 10 LP is the live 60 DAI,
    /// the attacker only approved the frozen 30 DAI, so the pull reverts and nothing moves.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC20 dai = e.underlying();
        CurveTricrypto curve = e.curve();
        NapierPool pool = e.pool();

        assertEq(curve.get_virtual_price(), 2e18, "setup: virtual price doubled");
        assertEq(curve.balanceOf(address(pool)), POOL_LP, "setup: pool holds 20 LP");
        uint256 trueBefore = curve.balanceOf(address(pool)) * curve.basket() / curve.totalSupply();
        assertEq(trueBefore, 120e18, "setup: pool LP is worth 120 DAI");

        vm.expectRevert(bytes("allow"));
        e.run();

        emit log_named_uint("pool LP after", curve.balanceOf(address(pool)));
        emit log_named_uint("pool DAI after", dai.balanceOf(address(pool)));
        emit log_named_uint("attacker DAI after", dai.balanceOf(address(e)));

        // The harm does not happen: no LP leaves the pool at the stale price.
        assertEq(curve.balanceOf(address(pool)), POOL_LP, "pool keeps its 20 LP");
        assertEq(dai.balanceOf(address(pool)), 0, "pool took no DAI");
        assertEq(curve.balanceOf(address(e)), 0, "attacker got no LP");
        assertEq(dai.balanceOf(address(e)), e.CAPITAL(), "attacker still has only its 30 DAI");
        assertEq(e.profit(), 0, "no profit");
        uint256 trueAfter = curve.balanceOf(address(pool)) * curve.basket() / curve.totalSupply()
            + dai.balanceOf(address(pool));
        assertEq(trueAfter, trueBefore, "pool true value still 120 DAI");
    }

    /// An honest buyer who pays the live price gets the LP, and the trade is fair:
    /// 10 LP cost 60 DAI, redeem for 60 PT = 60 DAI, pool true value unchanged.
    function test_patched_buyAtLivePriceIsFair() public {
        (MockERC20 dai, MockERC20 pt1, MockERC20 pt2, MockERC20 pt3, CurveTricrypto curve, PtIssuer issuer) =
            _curve(PT_EACH);
        NapierPool pool = new NapierPool(new PoolMath(), dai, curve);
        curve.transfer(address(pool), POOL_LP);
        pool.sync();
        uint256 trueBefore = curve.balanceOf(address(pool)) * curve.basket() / curve.totalSupply();

        uint256 lpBefore = curve.balanceOf(address(this));
        dai.mint(address(this), FAIR);
        dai.approve(address(pool), type(uint256).max);
        uint256 paid = pool.swapUnderlyingForExactBaseLpToken(BUY, address(this));
        emit log_named_uint("honest buyer paid DAI", paid);
        assertEq(paid, FAIR, "10 LP cost the live 60 DAI");
        assertEq(paid, BUY * 3 * curve.get_virtual_price() / 1e18, "quote = N_COINS * virtual price");
        assertEq(curve.balanceOf(address(this)) - lpBefore, BUY, "buyer received 10 LP");
        assertEq(pool.totalBaseLpt(), POOL_LP - BUY, "pool books 10 LP left");
        assertEq(pool.totalUnderlying(), FAIR, "pool books 60 DAI");

        (uint256 a, uint256 b, uint256 c) = curve.remove_liquidity(BUY, address(this));
        pt1.approve(address(issuer), a);
        pt2.approve(address(issuer), b);
        pt3.approve(address(issuer), c);
        issuer.redeemBasket(a, b, c);
        assertEq(dai.balanceOf(address(this)), FAIR, "buyer ends with what it paid: no profit");

        uint256 trueAfter = curve.balanceOf(address(pool)) * curve.basket() / curve.totalSupply()
            + dai.balanceOf(address(pool));
        assertEq(trueAfter, trueBefore, "pool true value unchanged");
    }

    /// At the initial 1:1:1:1 state (virtual price 1e18) the patched quote is the old
    /// 3 PT per LP, so pools whose LP has not grown price exactly as before.
    function test_patched_unchangedAtInitialVirtualPrice() public {
        (MockERC20 dai,,,, CurveTricrypto curve,) = _curve(LP_SUPPLY);
        assertEq(curve.get_virtual_price(), 1e18, "fresh pool: virtual price 1e18");
        NapierPool pool = new NapierPool(new PoolMath(), dai, curve);
        curve.transfer(address(pool), POOL_LP);
        pool.sync();

        uint256 lpBefore = curve.balanceOf(address(this));
        dai.mint(address(this), 30e18);
        dai.approve(address(pool), type(uint256).max);
        uint256 paid = pool.swapUnderlyingForExactBaseLpToken(BUY, address(this));
        emit log_named_uint("paid at vp 1e18", paid);
        assertEq(paid, 30e18, "10 LP at vp 1e18 is 30 PT = 30 DAI");
        assertEq(curve.balanceOf(address(this)) - lpBefore, BUY, "buyer received 10 LP");
    }

    function _curve(uint256 ptEach)
        internal
        returns (MockERC20 dai, MockERC20 pt1, MockERC20 pt2, MockERC20 pt3, CurveTricrypto curve, PtIssuer issuer)
    {
        dai = new MockERC20("Dai Stablecoin", "DAI", 18);
        pt1 = new MockERC20("Principal Token 1", "PT1", 18);
        pt2 = new MockERC20("Principal Token 2", "PT2", 18);
        pt3 = new MockERC20("Principal Token 3", "PT3", 18);
        curve = new CurveTricrypto(pt1, pt2, pt3);
        issuer = new PtIssuer(dai, pt1, pt2, pt3);
        pt1.mint(address(curve), ptEach);
        pt2.mint(address(curve), ptEach);
        pt3.mint(address(curve), ptEach);
        curve.mint(address(this), LP_SUPPLY);
        dai.mint(address(issuer), 3 * ptEach);
    }
}

// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): FoxLpBondsPool.stake()
// caps stakeAmount at the FOX the deposit actually buys (twice the FOX its USDT/2 swap
// returns), so the mint and the 3% inviter reward are sized at the execution price,
// not at the pre-trade spot quote. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/2026-08-FoxMarket.sol";

// Patch verification for the Fox Market LP-bond exploit.
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/2026-08-FoxMarket_exp.sol (test_exploit_spotPricedLpBond_drainsPair).
//
// Run (local deploy, no fork): forge test --offline -vv
contract FoxMarketPatchTest is Test {
    uint256 internal constant WAR_CHEST = 450_000_000 ether;

    /// Same attack, patched pool: the mint is sized at what 225M USDT really buys, so the
    /// inviter FOX sells for far less than the 450M deposit and run() reverts "no profit".
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MiniUSDT usdt = e.usdt();
        MintableERC20 fox = e.fox();
        address pair = e.pair();
        FoxLpBondsPool pool = e.pool();

        uint256 pairUsdtBefore = usdt.balanceOf(pair);
        uint256 pairFoxBefore = fox.balanceOf(pair);
        uint256 foxSupplyBefore = fox.totalSupply();
        (uint256 quote, ) = pool.getSwapPrice(0);
        emit log_named_uint("pre-trade quote (USDT per FOX)", quote);
        emit log_named_uint("stakeAmount the vulnerable pool would mint (FOX)", WAR_CHEST * 1e18 / quote);

        // What the patched stake() really mints: the FOX the attacker's 225M USDT buys, x2.
        uint256[] memory buys = e.router().getAmountsOut(WAR_CHEST / 2, _path(address(usdt), address(fox)));
        emit log_named_uint("stakeAmount the patched pool mints (FOX)", buys[1] * 2);
        emit log_named_uint("inviter FOX at the patched size", buys[1] * 2 * 300 / 10000);

        vm.expectRevert(bytes("no profit"));
        e.run();

        // Nothing happened: the pair keeps its reserves, no FOX was minted, the attacker
        // keeps its war chest (the whole stake() is rolled back) and books no profit.
        assertEq(usdt.balanceOf(pair), pairUsdtBefore, "pair USDT intact");
        assertEq(fox.balanceOf(pair), pairFoxBefore, "pair FOX intact");
        assertEq(fox.totalSupply(), foxSupplyBefore, "no FOX minted");
        assertEq(usdt.balanceOf(address(e)), WAR_CHEST, "attacker holds only its war chest");
        assertEq(e.profit(), 0, "no profit booked");
    }

    /// Same deposit, but without the profit check: shows what the attack would leave the
    /// attacker with on the patched pool (a large loss instead of a 519,604 USDT gain).
    function test_patched_attackLosesMoney() public {
        Exploit e = new Exploit();
        MiniUSDT usdt = e.usdt();
        MintableERC20 fox = e.fox();
        FoxLpBondsPool pool = e.pool();
        PancakeRouter router = e.router();

        vm.startPrank(address(e));
        usdt.approve(address(pool), type(uint256).max);
        (uint256 sp, ) = pool.getSwapPrice(0);
        pool.stake(WAR_CHEST, sp);
        uint256 inviterFox = fox.balanceOf(address(e));
        router.swapExactTokensForTokens(inviterFox, 0, _path(address(fox), address(usdt)), address(e), block.timestamp);
        vm.stopPrank();

        uint256 usdtAfter = usdt.balanceOf(address(e));
        emit log_named_uint("inviter FOX received", inviterFox);
        emit log_named_uint("USDT held after selling it", usdtAfter);
        emit log_named_uint("attacker loss (USDT)", WAR_CHEST - usdtAfter);
        assertLt(usdtAfter, WAR_CHEST, "attack must lose money on the patched pool");
    }

    /// The bond still works for an honest staker: a 10,000 USDT deposit is minted at the
    /// price its swap really executed at (within 1% of the quote: two 0.25% fees + the price impact of a 5,000 USDT buy),
    /// and the inviter gets 3% of that.
    function test_patched_honestStakeMintsAtExecutionPrice() public {
        Exploit e = new Exploit();
        MiniUSDT usdt = e.usdt();
        MintableERC20 fox = e.fox();
        MintableERC20 sfox = e.sfox();
        FoxLpBondsPool pool = e.pool();
        PancakeRouter router = e.router();
        address pair = e.pair();

        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        uint256 deposit = 10_000 ether;
        usdt.mint(alice, deposit);
        e.referral().setReferral(alice, bob);

        (uint256 sp, ) = pool.getSwapPrice(0);
        uint256 quoted = deposit * 1e18 / sp;
        uint256 expected = router.getAmountsOut(deposit / 2, _path(address(usdt), address(fox)))[1] * 2;
        uint256 deadLpBefore = PancakePair(pair).balanceOf(address(0xdead));

        vm.startPrank(alice);
        usdt.approve(address(pool), type(uint256).max);
        pool.stake(deposit, sp);
        vm.stopPrank();

        (, address user, uint256 amount) = pool.stakeInfoMap(0);
        emit log_named_uint("quoted stakeAmount (FOX)", quoted);
        emit log_named_uint("minted stakeAmount (FOX)", amount);

        assertEq(user, alice, "stake recorded for alice");
        assertEq(amount, expected, "stakeAmount = FOX the deposit bought");
        assertLt(amount, quoted, "never above the pre-trade quote");
        assertGt(amount, quoted * 99 / 100, "within 1% of the quote for a small deposit");
        assertEq(sfox.balanceOf(address(pool)), amount, "sFOX minted to the pool");
        assertEq(fox.balanceOf(bob), amount * 300 / 10000, "inviter gets 3%");
        assertGt(PancakePair(pair).balanceOf(address(0xdead)), deadLpBefore, "LP burned to dead");
        assertEq(usdt.balanceOf(address(pool)), 0, "no USDT left in the pool");
    }

    function _path(address a, address b) internal pure returns (address[] memory p) {
        p = new address[](2);
        p[0] = a;
        p[1] = b;
    }
}

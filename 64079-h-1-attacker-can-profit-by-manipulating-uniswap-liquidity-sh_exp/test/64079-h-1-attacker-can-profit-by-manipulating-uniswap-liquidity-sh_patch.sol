// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): stNXM.dexBalances() values the
// vault's Uniswap liquidity at a 30-minute TWAP instead of the slot0() spot price, the fix
// EaseDeFi shipped (stNXM-Contracts commit 40630a0). The mock pool gains the price
// accumulator a real Uniswap V3 pool already has (observe()). The Exploit, the Attacker and
// the attack they run are byte-for-byte the vulnerable file.
import "../patch/src/test/64079-h-1-attacker-can-profit-by-manipulating-uniswap-liquidity-sh.sol";

// Patch verification for finding 64079 (stNXM slot0 spot-price manipulation).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/64079-h-1-attacker-can-profit-by-manipulating-uniswap-liquidity-sh_exp.sol.
//
// Run offline: forge test --offline -vv
contract StNxmSlot0PatchTest is Test {
    uint256 constant FREE_LIQ = 20_000 ether;
    uint256 constant ATTACKER_SHARES = 10_000 ether;
    uint256 constant SWAP_IN = 10_000 ether;

    /// Same attack, patched vault: the same-tx swap no longer moves totalAssets, so the
    /// queued withdrawal pays the fair 7000 wNXM. That is less than the 10000 wNXM the
    /// attacker swapped into the pool, so run()'s payout bookkeeping
    /// (balAfter - balBefore + SWAP_IN) underflows and the whole run reverts.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        assertEq(e.fairPayout(), 7_000 ether, "setup: fair payout");

        vm.expectRevert(stdError.arithmeticError);
        e.run();

        // The same steps without run()'s bookkeeping: queue, swap 10k wNXM, finalize.
        stNXM vault = e.vault();
        MockToken wNXM = e.wNXM();
        MockUniV3Pool pool = e.pool();
        Attacker attacker = e.attacker();
        attacker.queue(vault, ATTACKER_SHARES);
        vm.prank(address(e));
        wNXM.transfer(address(attacker), SWAP_IN);
        attacker.attack(vault, pool, wNXM, SWAP_IN);

        // The swap really moved the spot price (reserve1 1000 -> 11000)...
        assertEq(pool.reserve1(), 11_000 ether, "spot reserves manipulated");
        // ...but the withdrawal is paid at the fair rate, not the inflated ~10333.
        uint256 payout = wNXM.balanceOf(address(attacker));
        emit log_named_decimal_uint("patched payout (wNXM)", payout, 18);
        assertLe(payout, e.fairPayout(), "no inflated payout");
        assertApproxEqAbs(payout, 7_000 ether, 1e3, "fair payout");
        // The remaining stakers keep at least their fair share of free liquidity.
        assertGe(vault.freeLiquidity(), FREE_LIQ - e.fairPayout(), "others not harmed");
    }

    /// Honest withdrawal still works and pays the fair rate.
    function test_patched_withdrawPaysFairRate() public {
        (stNXM vault, MockToken wNXM,) = _deploy();
        address user = address(0xBEEF);
        vault.mintShares(user, ATTACKER_SHARES);
        vault.mintShares(address(this), 20_000 ether);

        assertEq(vault.totalAssets(), 21_000 ether, "free 20000 + dex 1000");
        vm.startPrank(user);
        vault.requestWithdraw(ATTACKER_SHARES);
        vault.withdrawFinalize(user);
        vm.stopPrank();

        assertEq(wNXM.balanceOf(user), 7_000 ether, "10000 of 30000 shares = 7000 wNXM");
        assertEq(vault.freeLiquidity(), 13_000 ether, "free liquidity reduced by the payout");
    }

    /// The TWAP still follows the market: a price held for the whole 30-minute window is
    /// fully reflected, a price set in the current block is not reflected at all.
    function test_patched_twapFollowsSustainedPrice() public {
        (stNXM vault, MockToken wNXM, MockUniV3Pool pool) = _deploy();
        vm.warp(block.timestamp + 1 hours);

        wNXM.mint(address(this), SWAP_IN);
        wNXM.approve(address(pool), SWAP_IN);
        pool.swapToken1ForToken0(SWAP_IN, address(this));

        (uint256 assetsNow,) = vault.dexBalances();
        assertApproxEqAbs(assetsNow, 1_000 ether, 1e3, "same block: valued at the old price");

        vm.warp(block.timestamp + 15 minutes);
        (uint256 assetsHalf,) = vault.dexBalances();
        assertGt(assetsHalf, 1_000 ether, "half window: moving up");
        assertLt(assetsHalf, 11_000 ether, "half window: not there yet");

        vm.warp(block.timestamp + 15 minutes);
        (uint256 assetsFull, uint256 sharesFull) = vault.dexBalances();
        assertApproxEqRel(assetsFull, 11_000 ether, 1e12, "full window: new price");
        assertApproxEqRel(sharesFull, pool.reserve0(), 1e12, "full window: new share amount");
    }

    function _deploy() internal returns (stNXM vault, MockToken wNXM, MockUniV3Pool pool) {
        wNXM = new MockToken("wNXM", "wNXM");
        MockToken stSide = new MockToken("stSide", "stS");
        pool = new MockUniV3Pool(stSide, wNXM);
        vault = new stNXM(wNXM, pool);

        stSide.mint(address(this), 1_000 ether);
        wNXM.mint(address(this), FREE_LIQ + 1_000 ether);
        stSide.approve(address(pool), 1_000 ether);
        wNXM.approve(address(pool), 1_000 ether);
        pool.seed(1_000 ether, 1_000 ether);
        wNXM.approve(address(vault), FREE_LIQ);
        vault.fundFreeLiquidity(FREE_LIQ);
    }
}

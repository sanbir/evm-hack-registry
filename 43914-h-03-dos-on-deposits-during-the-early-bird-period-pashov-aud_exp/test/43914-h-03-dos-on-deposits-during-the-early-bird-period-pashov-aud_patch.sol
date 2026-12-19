// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Ulti.deposit sizes
// LP amounts from the live pool ratio, including during early bird. Everything
// else is byte-for-byte the vulnerable file, including the Exploit and the
// attack it runs.
import "../patch/src/test/43914-h-03-dos-on-deposits-during-the-early-bird-period-pashov-aud.sol";

// Patch verification for finding 43914 (early-bird deposits use a fixed price).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/43914-h-03-dos-on-deposits-during-the-early-bird-period-pashov-aud_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding43914PatchTest is Test {
    /// Same attack, patched Ulti: the 10 token deposit is no longer refused, so
    /// run()'s require(depositReverted) fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Pool pool = e.pool();
        Erc20 input = e.inputToken();
        Erc20 ulti = e.ulti();

        uint256 poolInBefore = pool.inputReserve();
        uint256 poolUltiBefore = pool.ultiReserve();
        uint256 exploitInBefore = input.balanceOf(address(e));
        assertEq(poolInBefore, 1000 ether, "setup: launch input reserve");
        assertEq(exploitInBefore, 260 ether, "setup: swap + deposit input");

        vm.expectRevert(bytes("deposit was not refused"));
        e.run();

        // run() rolled back: the swap never stuck, and the deposit was never refused.
        assertEq(pool.inputReserve(), poolInBefore, "pool input reserve intact");
        assertEq(pool.ultiReserve(), poolUltiBefore, "pool ulti reserve intact");
        assertEq(input.balanceOf(address(e)), exploitInBefore, "exploit still holds 260 input");
        assertEq(ulti.balanceOf(address(e)), 0, "exploit holds no ULTI");
        assertFalse(e.depositReverted(), "depositReverted rolled back");

        // Replay the same swap and deposit the exploit attempted. The deposit now lands.
        vm.startPrank(address(e));
        input.approve(address(pool), 250 ether);
        uint256 ultiOut = pool.swapInputForUlti(250 ether);
        input.approve(address(e.market()), 10 ether);
        e.market().deposit(10 ether);
        vm.stopPrank();

        assertEq(ultiOut, 2 * 10 ** 35, "same swap fill");
        assertGt(pool.inputReserve(), 1250 ether, "liquidity was added");
        assertEq(input.balanceOf(address(e)), 5 ether, "half the deposit stayed, half went to LP");
        emit log_named_uint("patched replay: pool input reserve", pool.inputReserve());
        emit log_named_uint("patched replay: ultiOut", ultiOut);
        emit log_named_uint("patched replay: depositPrice", 1e18 * pool.inputReserve() / pool.ultiReserve());
    }

    /// Honest deposits still work: at launch the live ratio equals 1000, and after
    /// the same 250 token swap a 10 token deposit adds liquidity instead of reverting.
    function test_patched_depositStillAddsLiquidity() public {
        uint256 priceLaunch = _launchDepositAddsLiquidity();
        (uint256 priceAfter, uint256 poolInAfter) = _depositAfterSwapAddsLiquidity();
        emit log_named_uint("functionality: launch price", priceLaunch);
        emit log_named_uint("functionality: price after swap", priceAfter);
        emit log_named_uint("functionality: pool input after", poolInAfter);
    }

    function _launchDepositAddsLiquidity() internal returns (uint256 priceLaunch) {
        Erc20 input = new Erc20("WETH");
        Erc20 ulti = new Erc20("ULTI");
        uint256 x = 1000 ether;
        uint256 y = 1000 ether * 1e15;
        Pool pool = new Pool(input, ulti, x, y);
        input.mint(address(pool), x);
        ulti.mint(address(pool), y);
        Ulti market = new Ulti(input, ulti, pool);
        ulti.mint(address(market), y);

        input.mint(address(this), 10 ether);
        input.approve(address(market), 10 ether);
        priceLaunch = 1e18 * pool.inputReserve() / pool.ultiReserve();
        assertEq(priceLaunch, 1000, "launch price matches 1e18/INITIAL_RATIO");
        market.deposit(10 ether);
        assertEq(pool.inputReserve(), 1005 ether, "5 input added at launch");
        assertEq(input.balanceOf(address(this)), 5 ether, "non-lp input remains");
    }

    function _depositAfterSwapAddsLiquidity() internal returns (uint256 priceAfter, uint256 poolInAfter) {
        Erc20 input = new Erc20("WETH");
        Erc20 ulti = new Erc20("ULTI");
        uint256 x = 1000 ether;
        uint256 y = 1000 ether * 1e15;
        Pool pool = new Pool(input, ulti, x, y);
        input.mint(address(pool), x);
        ulti.mint(address(pool), y);
        Ulti market = new Ulti(input, ulti, pool);
        ulti.mint(address(market), y);

        uint256 inputBefore = input.balanceOf(address(this));
        input.mint(address(this), 260 ether);
        input.approve(address(pool), 250 ether);
        uint256 ultiOut = pool.swapInputForUlti(250 ether);
        assertEq(ultiOut, 2 * 10 ** 35, "swap bought 2e35");
        uint256 spotAfter = pool.spotUltiPerInput();
        assertLt(spotAfter * 100, 1e33 * 99, "spot moved more than 1 percent");

        priceAfter = 1e18 * pool.inputReserve() / pool.ultiReserve();
        assertEq(priceAfter, 1562, "live price after the swap");
        input.approve(address(market), 10 ether);
        market.deposit(10 ether);
        poolInAfter = pool.inputReserve();
        assertEq(poolInAfter, 1255 ether, "5 input added after the swap");
        assertEq(input.balanceOf(address(this)), inputBefore + 5 ether, "swap 250 + LP 5 spent, 5 non-lp remains");

        // After the early-bird day the same live ratio still prices the deposit.
        vm.warp(block.timestamp + 1 days);
        input.mint(address(this), 5 ether);
        input.approve(address(market), 10 ether);
        market.deposit(10 ether);
        assertEq(pool.inputReserve(), poolInAfter + 5 ether, "deposit still works after early bird");
        poolInAfter = pool.inputReserve();
    }
}

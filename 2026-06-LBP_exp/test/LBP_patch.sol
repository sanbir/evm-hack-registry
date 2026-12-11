// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";
import {LBPAttack} from "./LBP_exp.sol";

// Patch verification for the LBP (Little Boy Plus, June 2026) drain.
//
// The fix (patch/fix.diff): LBPHashrate._harvest() returns early for the LBP/USDT pair,
// exactly as it already does for DEAD. The attack gets the pair credited with hashrate
// (a skim makes the pair the LP "source"), then pokes `hashrate.transferFrom(pair, dead, 0)`
// so `_harvest(pair)` mints ~115,092 LBP straight into the pair's balance, and sells that
// LBP for the pool's USDT. With the fix the pair is never paid, nothing is minted into the
// pool, and the attacker cannot repay its flash liquidity.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/...)
// compiled with the on-chain contract's exact compiler settings, immutables carried over;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-06-LBP_exp --match-path test/LBP_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
    function totalSupply() external view returns (uint256);
}

interface ILBPMin is IERC20Min {
    function rawBalanceOf(address) external view returns (uint256);
}

interface IHashrateMin is IERC20Min {
    function transferFrom(address, address, uint256) external returns (bool);
    function claim() external;
    function registeredLp(address) external view returns (uint256);
    function pendingRewards(address) external view returns (uint256);
}

interface IPairMin {
    function getReserves() external view returns (uint112, uint112, uint32);
    function mint(address to) external returns (uint256);
}

interface IRouterMin {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        address to,
        uint256 deadline
    ) external returns (uint256, uint256, uint256);
}

contract LBPPatchTest is Test {
    address constant PROFIT_RECEIVER_ = 0x515788797914Cb663114aEb806B3CFb6096F6D1A;
    address constant LBP_ = 0x88886f0fD371dfF856291bAdcEd45922bC888888;
    address constant PAIR_ = 0x00e3Ea08fD8CBaD955Ec5d2292Ad637670c31524;
    address constant USDT_ = 0x55d398326f99059fF775485246999027B3197955;
    address constant HASHRATE_ = 0x5E3cBc82D020be91a989Eb747934104E9AB585Fe;
    address constant ROUTER_ = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    // A fresh deployer: the historical attack deployer address already has code in the fork state.
    address constant BURNER = 0x00000000000000000000000000000000DeaDBeef;

    string constant PATCHED_RUNTIME = "patch/runtime/0x5e3cbc82d020be91a989eb747934104e9ab585fe.hex";

    ILBPMin constant lbp = ILBPMin(LBP_);
    IERC20Min constant usdt = IERC20Min(USDT_);
    IHashrateMin constant hashrate = IHashrateMin(HASHRATE_);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 104_727_183);
        vm.label(LBP_, "LBP");
        vm.label(PAIR_, "LBP/USDT pair");
        vm.label(HASHRATE_, "LBPHashrate");
        vm.label(USDT_, "USDT");
    }

    function _applyPatch() internal {
        vm.etch(HASHRATE_, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployAttack() internal returns (LBPAttack attack) {
        vm.prank(BURNER);
        attack = new LBPAttack();
    }

    /// Control: the unpatched LBPHashrate mints into the pair and the pool is drained.
    function test_vulnerable_pairDrained() public {
        uint256 pairUsdtBefore = usdt.balanceOf(PAIR_);
        uint256 profitBefore = PROFIT_RECEIVER_.balance;
        LBPAttack attack = _deployAttack();
        vm.prank(BURNER);
        attack.run();
        uint256 profit = PROFIT_RECEIVER_.balance - profitBefore;
        emit log_named_decimal_uint("vulnerable: profit receiver BNB", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", usdt.balanceOf(PAIR_), 18);
        assertGt(profit, 590 ether, "vulnerable LBP should be drained");
        assertLt(usdt.balanceOf(PAIR_), pairUsdtBefore / 4, "pair should lose most of its USDT");
    }

    /// The patched contract: the same attack reverts, nothing is minted, the pool keeps its USDT.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairUsdtBefore = usdt.balanceOf(PAIR_);
        uint256 pairLbpBefore = lbp.rawBalanceOf(PAIR_);
        uint256 lbpSupplyBefore = lbp.totalSupply();
        uint256 profitBefore = PROFIT_RECEIVER_.balance;

        LBPAttack attack = _deployAttack();
        // The dump no longer covers the flash liquidity: Moolah's repayment pull fails.
        vm.prank(BURNER);
        vm.expectRevert(bytes("transferFrom reverted"));
        attack.run();

        emit log_named_decimal_uint("patched: profit receiver BNB", PROFIT_RECEIVER_.balance - profitBefore, 18);
        emit log_named_decimal_uint("patched: pair USDT", usdt.balanceOf(PAIR_), 18);
        assertEq(PROFIT_RECEIVER_.balance, profitBefore, "no BNB profit");
        assertEq(usdt.balanceOf(PAIR_), pairUsdtBefore, "pair keeps its USDT");
        assertEq(lbp.rawBalanceOf(PAIR_), pairLbpBefore, "pair LBP unchanged");
        assertEq(lbp.totalSupply(), lbpSupplyBefore, "no LBP minted");
    }

    /// Control for the next test: on the original code, a zero-value poke mints the pair's
    /// accrued mining reward straight into its LBP balance (unbacked by USDT).
    function test_vulnerable_pairHarvestMintsIntoPool() public {
        uint256 minted = _pokePairAfterDonation();
        emit log_named_decimal_uint("vulnerable: LBP minted into the pair", minted, 18);
        assertGt(minted, 0, "original code mints into the pair");
    }

    /// Patched: the same poke on a pair that holds hashrate mints nothing into the pool.
    function test_patched_pairHarvestMintsNothing() public {
        _applyPatch();
        uint256 minted = _pokePairAfterDonation();
        emit log_named_decimal_uint("patched: LBP minted into the pair", minted, 18);
        assertEq(minted, 0, "nothing minted into the pair");
    }

    /// The patch keeps mining working for honest liquidity providers.
    function test_patched_lpProviderStillEarnsRewards() public {
        _applyPatch();
        address alice = _honestLpAdd(10_000 ether);
        uint256 h = hashrate.balanceOf(alice);
        emit log_named_decimal_uint("alice hashrate", h, 18);
        assertGt(h, 0, "addLp credits hashrate");
        assertGt(hashrate.registeredLp(alice), 0, "LP registered");

        vm.warp(block.timestamp + 1 days);
        uint256 before = lbp.rawBalanceOf(alice);
        vm.prank(alice);
        hashrate.claim();
        uint256 earned = lbp.rawBalanceOf(alice) - before;
        emit log_named_decimal_uint("alice LBP mined in 1 day", earned, 18);
        assertGt(earned, 0, "honest LP still earns mining rewards");
    }

    /// An EOA buys LBP and adds LBP/USDT liquidity the manual-atomic way the protocol supports
    /// (USDT to the pair first, then LBP, then pair.mint), then a follow-up op settles the credit.
    /// (The fork state has no factory getPair entry, so the PancakeSwap router cannot be used.)
    function _honestLpAdd(uint256 usdtAmount) internal returns (address alice) {
        alice = makeAddr("alice");
        deal(USDT_, alice, usdtAmount * 3);
        vm.startPrank(alice, alice);
        address[] memory path = new address[](2);
        path[0] = USDT_;
        path[1] = LBP_;
        usdt.approve(ROUTER_, type(uint256).max);
        IRouterMin(ROUTER_).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            usdtAmount, 0, path, alice, block.timestamp
        );
        uint256 lbpIn = lbp.rawBalanceOf(alice) / 2;
        (uint112 rUsdt, uint112 rLbp,) = IPairMin(PAIR_).getReserves();
        usdt.transfer(PAIR_, lbpIn * uint256(rUsdt) / uint256(rLbp));
        lbp.transfer(PAIR_, lbpIn);
        IPairMin(PAIR_).mint(alice);
        // Any later LBP op settles the staged LP credit.
        lbp.transfer(alice, 0);
        vm.stopPrank();
    }

    /// Hashrate that ends up on the pair, then the attack's zero-value poke a day later.
    function _pokePairAfterDonation() internal returns (uint256 minted) {
        address alice = _honestLpAdd(10_000 ether);
        uint256 h = hashrate.balanceOf(alice);
        assertGt(h, 0, "alice credited");
        vm.prank(alice);
        hashrate.transfer(PAIR_, h / 4);
        vm.warp(block.timestamp + 1 days);
        uint256 pairBefore = lbp.rawBalanceOf(PAIR_);
        hashrate.transferFrom(PAIR_, address(0xdead), 0);
        minted = lbp.rawBalanceOf(PAIR_) - pairBefore;
    }
}

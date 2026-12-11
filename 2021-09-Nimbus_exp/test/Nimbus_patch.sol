// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Nimbus pair exploit (Sep 2021).
//
// The fix (patch/fix.diff): NimbusPair.swap() scales the reserve side of the K check by
// 10000**2 instead of 1000**2, matching the balance side (balance * 10000 - amountIn * 15).
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/NimbusPair.sol) compiled with the on-chain contract's exact compiler settings;
// it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code the
// EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2021-09-Nimbus_exp --match-path test/Nimbus_patch.sol -vv

interface IUSDT {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external; // USDT returns nothing
}

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
}

interface INimbusPairMin {
    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata data) external;
    function getReserves() external view returns (uint112, uint112, uint32);
    function token0() external view returns (address);
    function token1() external view returns (address);
}

address constant PAIR = 0xc0A6B8c534FaD86dF8FA1AbB17084A70F86EDDc1; // NimbusPair (USDT/NBU)
address constant USDT = 0xdAC17F958D2ee523a2206206994597C13D831ec7; // token0
address constant NBU = 0xEB58343b36C7528F23CAAe63a150240241310049; // token1

/// The DeFiHackLabs attack from test/Nimbus_exp.sol (testExploit + NimbusCall), moved into
/// its own contract so it can run against both versions.
contract NimbusAttacker {
    function run() external {
        uint256 amount = IUSDT(USDT).balanceOf(PAIR) * 99 / 100;
        INimbusPairMin(PAIR).swap(amount, 0, address(this), abi.encodePacked(amount));
    }

    function NimbusCall(address, uint256 amount0, uint256, bytes calldata) external {
        IUSDT(USDT).transfer(PAIR, amount0 / 10);
    }
}

/// An honest flash-swap user: borrows USDT and repays it with the fee.
contract HonestFlashBorrower {
    uint256 public repayBps; // repayment in basis points of the borrowed amount

    constructor(uint256 _repayBps) {
        repayBps = _repayBps;
    }

    function borrow(uint256 amount) external {
        INimbusPairMin(PAIR).swap(amount, 0, address(this), abi.encodePacked(amount));
    }

    function NimbusCall(address, uint256 amount0, uint256, bytes calldata) external {
        IUSDT(USDT).transfer(PAIR, amount0 * repayBps / 10_000);
    }
}

contract NimbusPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xc0a6b8c534fad86df8fa1abb17084a70f86eddc1.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 13_225_516);
        vm.label(PAIR, "NimbusPair");
        vm.label(USDT, "USDT");
        vm.label(NBU, "NBU");
    }

    function _applyPatch() internal {
        vm.etch(PAIR, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched pair is drained (same attack, same fork block).
    function test_vulnerable_exploitDrainsUsdt() public {
        uint256 pairBefore = IUSDT(USDT).balanceOf(PAIR);
        NimbusAttacker attacker = new NimbusAttacker();
        attacker.run();
        uint256 profit = IUSDT(USDT).balanceOf(address(attacker));
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairBefore, 6);
        emit log_named_decimal_uint("vulnerable: pair USDT after", IUSDT(USDT).balanceOf(PAIR), 6);
        emit log_named_decimal_uint("vulnerable: attacker profit", profit, 6);
        assertEq(profit, 73_601_019, "vulnerable pair should lose 73.60 USDT");
    }

    /// The patched pair: the same attack reverts with 'Nimbus: K' and the pool keeps its USDT.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairUsdtBefore = IUSDT(USDT).balanceOf(PAIR);
        uint256 pairNbuBefore = IERC20Min(NBU).balanceOf(PAIR);
        (uint112 r0, uint112 r1,) = INimbusPairMin(PAIR).getReserves();

        NimbusAttacker attacker = new NimbusAttacker();
        vm.expectRevert(bytes("Nimbus: K"));
        attacker.run();

        (uint112 r0After, uint112 r1After,) = INimbusPairMin(PAIR).getReserves();
        emit log_named_decimal_uint("patched: pair USDT before", pairUsdtBefore, 6);
        emit log_named_decimal_uint("patched: pair USDT after", IUSDT(USDT).balanceOf(PAIR), 6);
        emit log_named_decimal_uint("patched: attacker USDT", IUSDT(USDT).balanceOf(address(attacker)), 6);
        assertEq(IUSDT(USDT).balanceOf(address(attacker)), 0, "attacker keeps nothing");
        assertEq(IUSDT(USDT).balanceOf(PAIR), pairUsdtBefore, "pool keeps its USDT");
        assertEq(IERC20Min(NBU).balanceOf(PAIR), pairNbuBefore, "pool keeps its NBU");
        assertEq(r0After, r0, "reserve0 unchanged");
        assertEq(r1After, r1, "reserve1 unchanged");
    }

    /// The patched pair still trades: an honest USDT -> NBU swap priced with the pair's
    /// total input fee (0.15% pair fee + 0.15% referral fee, quoted at 0.31%) succeeds,
    /// pays out the quoted NBU and does not lower the constant product.
    function test_patched_honestSwapStillWorks() public {
        _applyPatch();
        address alice = makeAddr("alice");
        uint256 amountIn = 10e6; // 10 USDT
        deal(USDT, alice, amountIn);

        (uint112 r0, uint112 r1,) = INimbusPairMin(PAIR).getReserves();
        uint256 inWithFee = amountIn * 9969;
        uint256 amountOut = inWithFee * r1 / (uint256(r0) * 10_000 + inWithFee);

        vm.startPrank(alice);
        IUSDT(USDT).transfer(PAIR, amountIn);
        INimbusPairMin(PAIR).swap(0, amountOut, alice, "");
        vm.stopPrank();

        (uint112 r0After, uint112 r1After,) = INimbusPairMin(PAIR).getReserves();
        emit log_named_decimal_uint("patched: alice NBU received", IERC20Min(NBU).balanceOf(alice), 18);
        assertEq(IERC20Min(NBU).balanceOf(alice), amountOut, "alice receives the quoted NBU");
        assertEq(uint256(r1After), uint256(r1) - amountOut, "reserve1 drops by the output");
        assertGe(uint256(r0After) * r1After, uint256(r0) * r1, "constant product does not decrease");

        // Asking for more than the invariant allows (a quote with no fee at all) reverts.
        deal(USDT, alice, amountIn);
        (r0, r1,) = INimbusPairMin(PAIR).getReserves();
        uint256 greedyOut = amountIn * r1 / (uint256(r0) + amountIn);
        vm.startPrank(alice);
        IUSDT(USDT).transfer(PAIR, amountIn);
        vm.expectRevert(bytes("Nimbus: K"));
        INimbusPairMin(PAIR).swap(0, greedyOut, alice, "");
        vm.stopPrank();
    }

    /// The patched pair still serves flash swaps that repay with the fee.
    function test_patched_flashSwapRepaidWithFeeStillWorks() public {
        _applyPatch();
        uint256 amount = IUSDT(USDT).balanceOf(PAIR) / 2;
        (uint112 r0, uint112 r1,) = INimbusPairMin(PAIR).getReserves();

        HonestFlashBorrower borrower = new HonestFlashBorrower(10_040); // repay 100.4%
        deal(USDT, address(borrower), amount); // enough to cover the fee
        uint256 borrowerBefore = IUSDT(USDT).balanceOf(address(borrower));
        borrower.borrow(amount);

        (uint112 r0After, uint112 r1After,) = INimbusPairMin(PAIR).getReserves();
        emit log_named_decimal_uint("patched: flash fee paid", borrowerBefore - IUSDT(USDT).balanceOf(address(borrower)), 6);
        assertGe(uint256(r0After) * r1After, uint256(r0) * r1, "constant product does not decrease");
        assertGt(r0After, r0, "pool earned the fee net of the referral cut");
    }
}

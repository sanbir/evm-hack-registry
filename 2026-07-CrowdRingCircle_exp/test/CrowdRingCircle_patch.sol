// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import {CrowdRingCircleDrain} from "./CrowdRingCircle.sol";

// Patch verification for the CrowdRingCircle (CRC, Jul 2026) pair-burn + premature sync() drain.
//
// The fix (patch/fix.diff): CRC's _update() no longer burns CRC out of the DEX pair's own
// balance and calls pair.sync() before the sold tokens are credited. A sell is now the 10%
// fee plus an ordinary transfer to the pair. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings, immutables carried over; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// The attack is the Playground's exploit: CrowdRingCircleDrain (test/CrowdRingCircle.sol)
// re-deploys the verbatim historical attack bytecode, called with the attacker EOA as
// msg.sender and tx.origin and 100 wei of value, exactly as the real CREATE tx.
//
// Run offline: _shared/run_poc.sh 2026-07-CrowdRingCircle_exp --match-path test/CrowdRingCircle_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
}

interface ICRC is IERC20Like {
    function feeReceiver() external view returns (address);
    function sellFeeRate() external view returns (uint256);
    function sellDestroyEnabled() external view returns (bool);
    function isDexPair(address) external view returns (bool);
}

interface IPancakePair {
    function token0() external view returns (address);
    function getReserves() external view returns (uint112, uint112, uint32);
}

interface IPancakeRouter {
    function getAmountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) external pure returns (uint256);
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

contract CrowdRingCirclePatchTest is Test {
    address constant ATTACKER = 0x34579eA92a07a88F5505dFaA4D99Ab94b2784087;
    IERC20Like constant USDT = IERC20Like(0x55d398326f99059fF775485246999027B3197955);
    ICRC constant CRC = ICRC(0x8581433150F2c48fF2eFE5A22B17C7d405054509);
    address constant PAIR = 0xd8799A644850c065388c22DF4eE0C28472922526;
    IPancakeRouter constant ROUTER = IPancakeRouter(0x10ED43C718714eb63d5aA57B78B54704E256024E);

    uint256 constant EXPLOIT_BLOCK = 110_301_524;
    string constant PATCHED_RUNTIME = "patch/runtime/0x8581433150f2c48ff2efe5a22b17c7d405054509.hex";

    function setUp() public {
        // Same fork point as the PoC: one block before the exploit tx.
        vm.createSelectFork("http://127.0.0.1:8546", EXPLOIT_BLOCK - 1);
        vm.label(ATTACKER, "AttackerEOA");
        vm.label(address(USDT), "USDT");
        vm.label(address(CRC), "CRC");
        vm.label(PAIR, "CRC/USDT_LP");
    }

    function _applyPatch() internal {
        bytes memory code = vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME)));
        vm.etch(address(CRC), code);
    }

    function _reserves() internal view returns (uint256 rUsdt, uint256 rCrc) {
        (uint112 r0, uint112 r1,) = IPancakePair(PAIR).getReserves();
        (rUsdt, rCrc) = IPancakePair(PAIR).token0() == address(USDT) ? (r0, r1) : (r1, r0);
    }

    /// The historical attack, run through the Playground's wrapper.
    function _deployDrain() internal returns (CrowdRingCircleDrain drain) {
        drain = new CrowdRingCircleDrain();
        vm.deal(ATTACKER, ATTACKER.balance + 100);
    }

    /// Control: on the original CRC the attacker walks away with ~201,359 USDT.
    function test_vulnerable_drainsPairUsdt() public {
        CrowdRingCircleDrain drain = _deployDrain();
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);
        (uint256 pairUsdtBefore,) = _reserves();

        vm.prank(ATTACKER, ATTACKER);
        drain.run{value: 100}();

        uint256 profit = USDT.balanceOf(ATTACKER) - attackerBefore;
        (uint256 pairUsdtAfter,) = _reserves();
        emit log_named_decimal_uint("vulnerable: attacker profit (USDT)", profit, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", pairUsdtAfter, 18);
        assertApproxEqAbs(profit, 201_359 ether, 1_000 ether, "vulnerable CRC should be drained");
        assertLt(pairUsdtAfter, 1 ether, "pair USDT side emptied");
    }

    /// Patched CRC: the same attack reverts as a whole; the pair and the attacker are untouched.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        CrowdRingCircleDrain drain = _deployDrain();
        uint256 attackerBefore = USDT.balanceOf(ATTACKER);
        uint256 pairUsdtBefore = USDT.balanceOf(PAIR);
        uint256 pairCrcBefore = CRC.balanceOf(PAIR);
        uint256 supplyBefore = CRC.totalSupply();

        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(bytes("attacker contract deployment failed"));
        drain.run{value: 100}();

        emit log_named_decimal_uint("patched: attacker USDT gain", USDT.balanceOf(ATTACKER) - attackerBefore, 18);
        emit log_named_decimal_uint("patched: pair USDT after", USDT.balanceOf(PAIR), 18);
        assertEq(USDT.balanceOf(ATTACKER), attackerBefore, "attacker gains nothing");
        assertEq(USDT.balanceOf(PAIR), pairUsdtBefore, "pair keeps its USDT");
        assertEq(CRC.balanceOf(PAIR), pairCrcBefore, "pair keeps its CRC");
        assertEq(CRC.totalSupply(), supplyBefore, "no CRC burned");
    }

    /// Patched CRC still sells normally: 10% fee to feeReceiver, 90% reaches the pair, the
    /// pair's cached reserve equals its real balance, and the seller is paid the constant-product
    /// price for the 90% that arrived, against the untouched pre-sale reserves.
    function test_patched_sellPaysFeeAndFairPrice() public {
        _applyPatch();
        address seller = makeAddr("seller");
        uint256 amount = 10_000 ether;
        deal(address(CRC), seller, amount);
        assertTrue(CRC.isDexPair(PAIR), "pair is registered");
        assertTrue(CRC.sellDestroyEnabled(), "sell-destroy flag still set in storage");

        address feeReceiver = CRC.feeReceiver();
        uint256 feeBefore = CRC.balanceOf(feeReceiver);
        uint256 supplyBefore = CRC.totalSupply();
        (uint256 rUsdt, uint256 rCrc) = _reserves();
        uint256 fee = amount * CRC.sellFeeRate() / 10_000;
        uint256 expectedOut = ROUTER.getAmountOut(amount - fee, rCrc, rUsdt);

        address[] memory path = new address[](2);
        path[0] = address(CRC);
        path[1] = address(USDT);
        vm.startPrank(seller);
        CRC.approve(address(ROUTER), amount);
        ROUTER.swapExactTokensForTokensSupportingFeeOnTransferTokens(amount, 0, path, seller, block.timestamp);
        vm.stopPrank();

        (uint256 rUsdtAfter, uint256 rCrcAfter) = _reserves();
        emit log_named_decimal_uint("patched: seller USDT received", USDT.balanceOf(seller), 18);
        emit log_named_decimal_uint("patched: expected (getAmountOut)", expectedOut, 18);
        assertEq(CRC.balanceOf(seller), 0, "seller spent all CRC");
        assertEq(CRC.balanceOf(feeReceiver) - feeBefore, fee, "10% fee paid");
        assertEq(CRC.totalSupply(), supplyBefore, "no CRC burned out of the pair");
        assertEq(rCrcAfter, rCrc + amount - fee, "pair received the 90%");
        assertEq(rCrcAfter, CRC.balanceOf(PAIR), "cached reserve == real balance");
        assertEq(USDT.balanceOf(seller), expectedOut, "fair constant-product price");
        assertEq(rUsdtAfter, rUsdt - expectedOut, "USDT side paid exactly that");
    }

    /// Plain wallet-to-wallet transfers are unaffected by the patch.
    function test_patched_walletTransferUnchanged() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(address(CRC), alice, 1_000 ether);
        vm.prank(alice);
        CRC.transfer(bob, 400 ether);
        assertEq(CRC.balanceOf(alice), 600 ether);
        assertEq(CRC.balanceOf(bob), 400 ether);
    }
}

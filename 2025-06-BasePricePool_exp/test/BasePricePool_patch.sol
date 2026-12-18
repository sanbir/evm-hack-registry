// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "../interface.sol";
import {
    BasePricePoolAttack,
    BASE_PRICE_POOL,
    DODO_USDT_POOL,
    PANCAKE_ROUTER,
    USDT_TOKEN,
    QCD_TOKEN,
    GOUT_TOKEN,
    FLASH_USDT_AMOUNT
} from "./BasePricePool_exp.sol";

// Patch verification for the BasePricePool (June 2025, BSC) redemption-rate exploit.
//
// The fix (patch/fix.diff): getWithdrawOut() no longer subtracts the QCD held by the
// two PancakeSwap pairs from the circulating supply. The rate becomes
// GOUT reserve / (QCD totalSupply - QCD at 0xdead): LP-held QCD, which anyone can buy
// out and redeem, shares the reserve like any other QCD, and no AMM trade can move the
// rate. The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/BasePricePool.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-06-BasePricePool_exp --match-path test/BasePricePool_patch.sol -vv

interface IBasePricePoolView {
    function withdrawGOUT(uint256 amount) external;
    function getWithdrawOut(uint256 amountIn) external view returns (uint256);
}

interface IRouterFot {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

contract BasePricePoolPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x53fef7d598a2db0920b2a9fdf27e5c401dc9ff85.hex";
    address constant RECEIVER = 0xd9A34AF0b97f13871287C317ea0e1E8C00BE0630;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    IERC20 constant USDT = IERC20(USDT_TOKEN);
    IERC20 constant QCD = IERC20(QCD_TOKEN);
    IERC20 constant GOUT = IERC20(GOUT_TOKEN);
    IBasePricePoolView constant POOL = IBasePricePoolView(BASE_PRICE_POOL);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 51_713_981);
        vm.label(BASE_PRICE_POOL, "BasePricePool");
        vm.label(QCD_TOKEN, "QCD");
        vm.label(GOUT_TOKEN, "GOUT");
        vm.label(USDT_TOKEN, "USDT");
    }

    function _applyPatch() internal {
        vm.etch(BASE_PRICE_POOL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _fundedAttack() internal returns (BasePricePoolAttack attack) {
        // CREATE2: the fork state already has code at this test's plain CREATE address
        // (the reason the original testExploit fails with CreateCollision).
        attack = new BasePricePoolAttack{salt: bytes32("BasePricePool patch")}(RECEIVER);
        // Same flash-loan model as the PoC: DODO's 1,900 USDT, repaid at the end of execute().
        vm.prank(DODO_USDT_POOL);
        USDT.transfer(address(attack), FLASH_USDT_AMOUNT);
    }

    /// Control: on the original code the attack nets ~801 USDT out of the GOUT reserve.
    function test_vulnerable_exploitProfits() public {
        uint256 receiverBefore = USDT.balanceOf(RECEIVER);
        uint256 goutBefore = GOUT.balanceOf(BASE_PRICE_POOL);
        BasePricePoolAttack attack = _fundedAttack();
        attack.execute();
        uint256 profit = USDT.balanceOf(RECEIVER) - receiverBefore;
        emit log_named_decimal_uint("vulnerable: attacker profit (USDT)", profit, 18);
        emit log_named_decimal_uint("vulnerable: GOUT paid out by the pool", goutBefore - GOUT.balanceOf(BASE_PRICE_POOL), 18);
        assertGt(profit, 790 ether, "vulnerable pool should be drained");
    }

    /// The patched contract: the same attack loses money, so its flash-loan repayment reverts
    /// and the whole transaction (QCD buy, redemption, GOUT sale) is rolled back.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 receiverBefore = USDT.balanceOf(RECEIVER);
        uint256 goutBefore = GOUT.balanceOf(BASE_PRICE_POOL);
        BasePricePoolAttack attack = _fundedAttack();

        // What the patched rate would pay for the attacker's QCD, and what that GOUT sells for.
        uint256 snap = vm.snapshotState();
        _logPatchedAttackShortfall(attack);
        vm.revertToState(snap);

        vm.expectRevert("BEP20: transfer amount exceeds balance");
        attack.execute();

        assertEq(GOUT.balanceOf(BASE_PRICE_POOL), goutBefore, "pool keeps its GOUT reserve");
        assertEq(USDT.balanceOf(RECEIVER), receiverBefore, "attacker gains nothing");
        assertEq(USDT.balanceOf(address(attack)), FLASH_USDT_AMOUNT, "attack contract still holds only the loan");
    }

    /// Replays the attack's buy, redeem and sell without the final repayment, to log the numbers.
    function _logPatchedAttackShortfall(BasePricePoolAttack attack) internal {
        vm.startPrank(address(attack));
        address[] memory p = new address[](2);
        p[0] = USDT_TOKEN;
        p[1] = QCD_TOKEN;
        IRouterFot(PANCAKE_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            FLASH_USDT_AMOUNT, 1, p, address(attack), block.timestamp + 1 hours
        );
        uint256 qcd = QCD.balanceOf(address(attack));
        uint256 goutBefore = GOUT.balanceOf(BASE_PRICE_POOL);
        POOL.withdrawGOUT(qcd);
        emit log_named_decimal_uint("patched: GOUT paid out by the pool", goutBefore - GOUT.balanceOf(BASE_PRICE_POOL), 18);
        p[0] = GOUT_TOKEN;
        p[1] = USDT_TOKEN;
        IRouterFot(PANCAKE_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            GOUT.balanceOf(address(attack)), 1, p, address(attack), block.timestamp + 1 hours
        );
        emit log_named_decimal_uint("patched: USDT back after the GOUT sale (loan is 1900)", USDT.balanceOf(address(attack)), 18);
        vm.stopPrank();
    }

    /// The patch keeps redemption working: a QCD holder redeems at
    /// GOUT reserve / (totalSupply - dead), the QCD is burned, and an AMM trade does not move the rate.
    function test_patched_holderRedeemsAtReserveRate() public {
        _applyPatch();
        address alice = makeAddr("alice");

        // Alice buys QCD on PancakeSwap in one transaction ...
        deal(USDT_TOKEN, alice, 500 ether);
        vm.startPrank(alice);
        USDT.approve(PANCAKE_ROUTER, type(uint256).max);
        address[] memory p = new address[](2);
        p[0] = USDT_TOKEN;
        p[1] = QCD_TOKEN;
        IRouterFot(PANCAKE_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            500 ether, 1, p, alice, block.timestamp + 1 hours
        );
        vm.stopPrank();
        uint256 qcd = QCD.balanceOf(alice);
        assertGt(qcd, 0);

        // ... and a large AMM trade by someone else leaves her quote unchanged.
        uint256 quoteBefore = POOL.getWithdrawOut(1e27);
        address bob = makeAddr("bob");
        deal(USDT_TOKEN, bob, 1_900 ether);
        vm.startPrank(bob);
        USDT.approve(PANCAKE_ROUTER, type(uint256).max);
        IRouterFot(PANCAKE_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            1_900 ether, 1, p, bob, block.timestamp + 1 hours
        );
        vm.stopPrank();
        assertEq(POOL.getWithdrawOut(1e27), quoteBefore, "AMM trades do not move the redemption rate");

        // Redemption pays the reserve-backed amount and burns the QCD.
        uint256 reserve = GOUT.balanceOf(BASE_PRICE_POOL);
        uint256 deadBefore = QCD.balanceOf(DEAD);
        uint256 supply = QCD.totalSupply();
        uint256 goutBefore = GOUT.balanceOf(alice);
        vm.startPrank(alice);
        QCD.approve(BASE_PRICE_POOL, type(uint256).max);
        POOL.withdrawGOUT(qcd);
        vm.stopPrank();

        uint256 burned = QCD.balanceOf(DEAD) - deadBefore; // the QCD the pool received and burned
        uint256 expected = burned * reserve / (supply - deadBefore);
        assertGt(burned, 0, "redeemed QCD is burned");
        assertLe(burned, qcd);
        assertEq(QCD.balanceOf(alice), qcd - burned, "alice's QCD left her wallet");
        assertEq(GOUT.balanceOf(BASE_PRICE_POOL), reserve - expected, "pool pays exactly the reserve share");
        assertGt(GOUT.balanceOf(alice), goutBefore, "alice receives GOUT");
        // The redemption is pro-rata, so the remaining holders' rate is unchanged (up to rounding).
        // Together with the AMM check above, no buy-and-redeem sequence can lower the quote for the
        // holders left. On the vulnerable formula every buy out of a pair raised the denominator and
        // lowered it for everyone.
        assertApproxEqAbs(POOL.getWithdrawOut(1e27), quoteBefore, 1, "redemption does not dilute remaining holders");
        emit log_named_decimal_uint("patched: alice redeemed QCD", burned, 18);
        emit log_named_decimal_uint("patched: GOUT paid by the pool", expected, 18);
    }
}

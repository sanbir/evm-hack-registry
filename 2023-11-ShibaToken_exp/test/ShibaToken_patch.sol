// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import "forge-std/Test.sol";
import {ShibaToken, ISHIBA, ICO, IERC20} from "./2023-11-ShibaToken.sol";

// Patch verification for the SHIBAINU DAO (BSC, Nov 2023) lock bypass.
//
// The fix (patch/fix.diff): Token.transferLockToken() and Token.batchTransferLockToken()
// check the sender's available (unlocked) balance before moving tokens, the same check the
// overridden transfer()/transferFrom() already make. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// The attack is the Playground's exploit contract (test/2023-11-ShibaToken.sol), the
// cheatcode-free port of test/ShibaToken_exp.sol.
//
// Run offline: _shared/run_poc.sh 2023-11-ShibaToken_exp --match-path test/ShibaToken_patch.sol -vv

interface IRouterV2 {
    function swapExactTokensForTokensSupportingFeeOnTransferTokens(
        uint256 amountIn,
        uint256 amountOutMin,
        address[] calldata path,
        address to,
        uint256 deadline
    ) external;
}

interface ISHIBALock {
    function getAvailableBalance(address wallet) external view returns (uint256);
    function getLockedBalance(address wallet) external view returns (uint256);
    function transferLockToken(address wallet, uint256 amount) external;
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address wallet) external view returns (uint256);
    function unlock() external;
}

contract ShibaTokenPatchTest is Test {
    address constant TOKEN = 0x13B1F2E227cA6f8e08aC80368fd637f5084F10a5;
    ISHIBA constant SHIBA = ISHIBA(TOKEN);
    ISHIBALock constant SHIBA_LOCK = ISHIBALock(TOKEN);
    ICO constant PRESALE = ICO(0xA4227de36398851aEBf4A2506008D0Aab2dd0E71);
    IERC20 constant USDT = IERC20(0x55d398326f99059fF775485246999027B3197955);
    IERC20 constant WBNB = IERC20(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
    address constant PAIR = 0xa19D2674A8E2709a92e04403F721d8448f802e1f; // SHIBA/USDT
    address constant COLLECTOR = 0x1874726c8c9a501836929F495A8b44968FBfdad8;
    string constant PATCHED_RUNTIME = "patch/runtime/0x13b1f2e227ca6f8e08ac80368fd637f5084f10a5.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 33_528_882);
        vm.label(TOKEN, "SHIBA Token");
        vm.label(address(PRESALE), "ICO");
        vm.label(PAIR, "SHIBA/USDT pair");
    }

    function _applyPatch() internal {
        vm.etch(TOKEN, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The sparse fork state never captured Token.unlockTime (slot 8): the attack does not
    /// read it. Restore its real value, 1696118400 (2023-10-01; the constructor value, and
    /// still what unlockTime() returns on BSC; setUnLockTime() only accepts future times).
    function _restoreUnlockTime() internal {
        vm.store(TOKEN, bytes32(uint256(8)), bytes32(uint256(1_696_118_400)));
    }

    function _deployAttacker() internal returns (ShibaToken attacker) {
        attacker = new ShibaToken{salt: bytes32(uint256(0x5418a))}();
    }

    /// Control: on the original Token the same attack drains the pool.
    function test_vulnerable_exploitDrainsPool() public {
        uint256 pairUsdtBefore = USDT.balanceOf(PAIR);
        uint256 collectorBefore = WBNB.balanceOf(COLLECTOR);

        _deployAttacker().test();

        uint256 drained = pairUsdtBefore - USDT.balanceOf(PAIR);
        uint256 profit = WBNB.balanceOf(COLLECTOR) - collectorBefore;
        emit log_named_decimal_uint("vulnerable: pool USDT drained", drained, 18);
        emit log_named_decimal_uint("vulnerable: WBNB profit to collector", profit, 18);
        assertGt(drained, 30_000 ether, "pool should lose > 30k USDT");
        assertGt(profit, 100 ether, "attacker keeps ~101.70 WBNB");
    }

    /// The patched Token: the same attack reverts at the lock bypass; the pool is untouched.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 pairUsdtBefore = USDT.balanceOf(PAIR);
        uint256 pairShibaBefore = SHIBA.balanceOf(PAIR);
        uint256 collectorBefore = WBNB.balanceOf(COLLECTOR);

        ShibaToken attacker = _deployAttacker();
        vm.expectRevert(bytes("Not Enough Available Token"));
        attacker.test();

        emit log_named_decimal_uint("patched: pool USDT after", USDT.balanceOf(PAIR), 18);
        emit log_named_decimal_uint("patched: pool SHIBA after", SHIBA.balanceOf(PAIR), 18);
        assertEq(USDT.balanceOf(PAIR), pairUsdtBefore, "pool keeps its USDT");
        assertEq(SHIBA.balanceOf(PAIR), pairShibaBefore, "no SHIBA dumped into the pool");
        assertEq(WBNB.balanceOf(COLLECTOR), collectorBefore, "no profit");
        assertEq(SHIBA.balanceOf(address(attacker)), 0, "attacker holds no SHIBA");
    }

    /// The presale still works; its tokens arrive locked and no helper can move them.
    function test_patched_presaleTokensStayLocked() public {
        _applyPatch();
        address buyer = makeAddr("buyer");
        vm.deal(buyer, 1 ether);

        vm.prank(buyer);
        PRESALE.buyByBnb{value: 1 ether}(address(0));
        uint256 bought = SHIBA.balanceOf(buyer);
        emit log_named_decimal_uint("patched: SHIBA bought for 1 BNB", bought, 18);
        assertGt(bought, 0, "presale delivers tokens");
        assertEq(SHIBA_LOCK.getLockedBalance(buyer), bought, "all of it is locked");
        assertEq(SHIBA_LOCK.getAvailableBalance(buyer), 0, "nothing available");

        ISHIBA.Airdrop[] memory drops = new ISHIBA.Airdrop[](1);
        drops[0] = ISHIBA.Airdrop(PAIR, bought);
        vm.startPrank(buyer);
        vm.expectRevert(bytes("Not Enough Available Token"));
        SHIBA.batchTransferLockToken(drops);
        vm.expectRevert(bytes("Not Enough Available Token"));
        SHIBA_LOCK.transferLockToken(PAIR, bought);
        vm.expectRevert(bytes("Not Enough Available Token"));
        SHIBA_LOCK.transfer(PAIR, bought);
        vm.stopPrank();
        assertEq(SHIBA.balanceOf(buyer), bought, "tokens stay with the buyer");
    }

    /// Unlocked tokens still move through the helpers: once vesting releases tokens via
    /// unlock(), exactly the released amount can be airdropped (locked again at the recipient).
    function test_patched_unlockedTokensStillTransferable() public {
        _applyPatch();
        address buyer = makeAddr("buyer");
        address friend = makeAddr("friend");
        vm.deal(buyer, 1 ether);
        vm.prank(buyer);
        PRESALE.buyByBnb{value: 1 ether}(address(0));
        uint256 bought = SHIBA.balanceOf(buyer);

        // Vesting releases 1% per 30 days, counted from unlockTime (2023-10-01, already past).
        _restoreUnlockTime();
        vm.warp(block.timestamp + 1 days);
        vm.prank(buyer);
        SHIBA_LOCK.unlock();
        uint256 available = SHIBA_LOCK.getAvailableBalance(buyer);
        emit log_named_decimal_uint("patched: SHIBA bought", bought, 18);
        emit log_named_decimal_uint("patched: unlocked by vesting", available, 18);
        assertGt(available, 0, "vesting released some tokens");
        assertLt(available, bought / 50, "about 1.6% released (47 days at 1% per 30 days)");

        ISHIBA.Airdrop[] memory drops = new ISHIBA.Airdrop[](1);
        drops[0] = ISHIBA.Airdrop(friend, available + 1);
        vm.prank(buyer);
        vm.expectRevert(bytes("Not Enough Available Token"));
        SHIBA.batchTransferLockToken(drops);

        drops[0] = ISHIBA.Airdrop(friend, available);
        vm.prank(buyer);
        SHIBA.batchTransferLockToken(drops);
        assertEq(SHIBA.balanceOf(friend), available, "friend received the unlocked tokens");
        assertEq(SHIBA_LOCK.getLockedBalance(friend), available, "and they are locked for the friend");
        assertEq(SHIBA_LOCK.getAvailableBalance(buyer), 0, "buyer used up its unlocked balance");
    }

    /// Variant on the patched Token: buy with the same 20 BNB, release what vesting allows
    /// (unlock()) and sell it through the normal transfer path. It loses money: the patch
    /// removes the cash-out, not just this transaction.
    function test_patched_unlockAndSellIsUnprofitable() public {
        _applyPatch();
        _restoreUnlockTime();
        address attacker = makeAddr("attacker");
        address router = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
        vm.deal(attacker, 20 ether);

        vm.startPrank(attacker);
        PRESALE.buyByBnb{value: 20 ether}(address(0));
        SHIBA_LOCK.unlock();
        uint256 sellable = SHIBA_LOCK.getAvailableBalance(attacker);
        IERC20(TOKEN).approve(router, sellable);
        address[] memory path = new address[](3);
        path[0] = TOKEN;
        path[1] = address(USDT);
        path[2] = address(WBNB);
        IRouterV2(router).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            sellable, 0, path, attacker, block.timestamp
        );
        vm.stopPrank();

        uint256 wbnbOut = WBNB.balanceOf(attacker);
        emit log_named_decimal_uint("patched variant: SHIBA bought", SHIBA_LOCK.getLockedBalance(attacker) + sellable, 18);
        emit log_named_decimal_uint("patched variant: SHIBA unlocked and sold", sellable, 18);
        emit log_named_decimal_uint("patched variant: WBNB back for 20 BNB", wbnbOut, 18);
        assertLt(wbnbOut, 20 ether, "selling the unlocked part returns less than the 20 BNB paid");
    }
}

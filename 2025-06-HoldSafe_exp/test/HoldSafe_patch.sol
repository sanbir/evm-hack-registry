// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "./HoldSafe_exp.sol";

// Patch verification for the HoldSafe (June 2025, BSC) spot-price referral drain.
//
// The fix (patch/fix.diff): getTokenAmountFromUSDT() -- the USDT->HS conversion that
// Stake(), Claim() and Rewards() all use -- reverts with "HS price moved this block" when
// the HS/WBNB pair's reserves were already updated in the current block. The patched
// runtime in patch/runtime/<address>.hex is the patched source (patch/src/Hold_Safe.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground
// runs in "Patched" mode.
//
// The attack (HoldSafeAttack / StakeHelper) is imported unchanged from test/HoldSafe_exp.sol.
//
// Run offline: _shared/run_poc.sh 2025-06-HoldSafe_exp --match-path test/HoldSafe_patch.sol -vv

interface IHoldSafePatchView {
    function Stake(uint256 usdtAmount, address referrer) external;
    function Rewards() external;
    function referrerRewards(address account) external view returns (uint256);
    function maxWithdraw(address account) external view returns (uint256);
    function referrers(address account) external view returns (address);
    function getTokenAmountFromUSDT(uint256 usdtAmount) external view returns (uint256);
    function pId() external view returns (uint256);
}

contract HoldSafePatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x2496b87189d5ae18d4d83b8a7039b0c8a07d98d4.hex";
    IHoldSafePatchView constant HOLD_SAFE = IHoldSafePatchView(HOLD_SAFE_STAKING);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 51_758_376);
        vm.label(HOLD_SAFE_STAKING, "Hold Safe staking");
        vm.label(HS_WBNB_PAIR, "HS/WBNB pair");
        vm.label(HS_TOKEN, "HS");
        vm.label(WBNB_TOKEN, "WBNB");
    }

    function _applyPatch() internal {
        vm.etch(HOLD_SAFE_STAKING, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Same setup as testExploit(): the DODO pool's 224 WBNB flash capital is handed to a
    /// fresh attack contract before execute(). The attack contract is deployed with CREATE2:
    /// the fork state already has code at this test contract's first CREATE address
    /// (testExploit() itself fails with CreateCollision for that reason).
    function _prepareAttack() internal returns (HoldSafeAttack attack) {
        attack = new HoldSafeAttack{salt: bytes32("holdsafe-patch")}(ATTACKER);
        vm.prank(DODO_WBNB_POOL);
        IERC20(WBNB_TOKEN).transfer(address(attack), FLASH_WBNB_AMOUNT);
    }

    /// Advance to a new block, as separate user transactions would be.
    function _nextBlock() internal {
        vm.roll(block.number + 1);
        vm.warp(block.timestamp + 3);
    }

    /// Control: on the original code the attack stakes 70 cheap positions and drains HS.
    function test_vulnerable_exploitDrainsHoldSafe() public {
        uint256 hsBefore = IERC20(HS_TOKEN).balanceOf(HOLD_SAFE_STAKING);
        uint256 pIdBefore = HOLD_SAFE.pId();
        HoldSafeAttack attack = _prepareAttack();
        attack.execute();

        uint256 profit = IERC20(WBNB_TOKEN).balanceOf(ATTACKER);
        uint256 hsAfter = IERC20(HS_TOKEN).balanceOf(HOLD_SAFE_STAKING);
        emit log_named_decimal_uint("vulnerable: attacker WBNB profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: Hold_Safe HS before", hsBefore, 8);
        emit log_named_decimal_uint("vulnerable: Hold_Safe HS after", hsAfter, 8);
        emit log_named_uint("vulnerable: stakes booked", HOLD_SAFE.pId() - pIdBefore);
        assertGt(profit, 5 ether, "vulnerable Hold_Safe should be drained");
        assertLt(hsAfter, hsBefore, "Hold_Safe should lose HS");
    }

    /// The patched contract: the same attack reverts at the first Stake(); nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 hsBefore = IERC20(HS_TOKEN).balanceOf(HOLD_SAFE_STAKING);
        uint256 pIdBefore = HOLD_SAFE.pId();
        uint256 attackerBefore = IERC20(WBNB_TOKEN).balanceOf(ATTACKER);
        HoldSafeAttack attack = _prepareAttack();

        vm.expectRevert(bytes("HS price moved this block"));
        attack.execute();

        emit log_named_decimal_uint("patched: attacker WBNB profit", IERC20(WBNB_TOKEN).balanceOf(ATTACKER) - attackerBefore, 18);
        emit log_named_decimal_uint("patched: Hold_Safe HS after", IERC20(HS_TOKEN).balanceOf(HOLD_SAFE_STAKING), 8);
        assertEq(IERC20(WBNB_TOKEN).balanceOf(ATTACKER), attackerBefore, "attacker must not profit");
        assertEq(IERC20(HS_TOKEN).balanceOf(HOLD_SAFE_STAKING), hsBefore, "Hold_Safe keeps its HS");
        assertEq(HOLD_SAFE.pId(), pIdBefore, "no stake booked");
        assertEq(IERC20(WBNB_TOKEN).balanceOf(address(attack)), FLASH_WBNB_AMOUNT, "flash capital untouched");
    }

    /// Honest flow on the patched contract: stakes priced at the untouched (start-of-block)
    /// quote, a referral reward is credited and later paid out in HS at that quote.
    function test_patched_stakeAndReferralRewardStillWork() public {
        _applyPatch();
        _nextBlock();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        // Alice stakes 2,000 USDT with no referrer: she pays the fair HS quote.
        uint256 aliceCost = HOLD_SAFE.getTokenAmountFromUSDT(MAX_STAKE_USDT);
        deal(HS_TOKEN, alice, aliceCost * 2);
        uint256 hsBefore = IERC20(HS_TOKEN).balanceOf(HOLD_SAFE_STAKING);
        uint256 pIdBefore = HOLD_SAFE.pId();
        vm.startPrank(alice);
        IERC20(HS_TOKEN).approve(HOLD_SAFE_STAKING, type(uint256).max);
        HOLD_SAFE.Stake(MAX_STAKE_USDT, address(0));
        vm.stopPrank();
        emit log_named_decimal_uint("patched: HS cost of a 2,000 USDT stake (fair quote)", aliceCost, 8);
        assertEq(HOLD_SAFE.pId(), pIdBefore + 1, "stake booked");
        assertEq(IERC20(HS_TOKEN).balanceOf(alice), aliceCost, "alice paid exactly the quote");
        assertEq(IERC20(HS_TOKEN).balanceOf(HOLD_SAFE_STAKING), hsBefore + aliceCost, "HS received");
        assertEq(HOLD_SAFE.maxWithdraw(alice), 6_000 ether, "15% x 20 claims");

        // Bob stakes 500 USDT in a later block, referred by Alice: Alice earns 10% = 50 USDT.
        _nextBlock();
        uint256 bobCost = HOLD_SAFE.getTokenAmountFromUSDT(500 ether);
        deal(HS_TOKEN, bob, bobCost);
        vm.startPrank(bob);
        IERC20(HS_TOKEN).approve(HOLD_SAFE_STAKING, type(uint256).max);
        HOLD_SAFE.Stake(500 ether, alice);
        vm.stopPrank();
        assertEq(HOLD_SAFE.referrers(bob), alice, "referral recorded");
        assertEq(HOLD_SAFE.referrerRewards(alice), 50 ether, "level-1 reward");

        // Alice claims her referral reward in a later block, paid in HS at the quote.
        _nextBlock();
        uint256 expectedHs = HOLD_SAFE.getTokenAmountFromUSDT(50 ether);
        uint256 aliceHsBefore = IERC20(HS_TOKEN).balanceOf(alice);
        vm.prank(alice);
        HOLD_SAFE.Rewards();
        uint256 received = IERC20(HS_TOKEN).balanceOf(alice) - aliceHsBefore;
        emit log_named_decimal_uint("patched: alice referral reward received (HS)", received, 8);
        assertEq(received, expectedHs, "reward paid at the quote");
        assertEq(HOLD_SAFE.referrerRewards(alice), 0, "reward reset");
        assertEq(HOLD_SAFE.maxWithdraw(alice), 6_000 ether - 50 ether, "budget reduced");
    }

    /// The guard itself: after a swap on the HS/WBNB pair, quotes are refused for the rest of
    /// that block and accepted again from the next block on.
    function test_patched_quoteRefusedOnlyInTheTradedBlock() public {
        _applyPatch();
        _nextBlock();
        uint256 quoteBefore = HOLD_SAFE.getTokenAmountFromUSDT(MAX_STAKE_USDT);

        address trader = makeAddr("trader");
        deal(WBNB_TOKEN, trader, 1 ether);
        address[] memory path = new address[](2);
        path[0] = WBNB_TOKEN;
        path[1] = HS_TOKEN;
        vm.startPrank(trader);
        IERC20(WBNB_TOKEN).approve(PANCAKE_ROUTER, type(uint256).max);
        IPancakeRouterFeeOnTransfer(PANCAKE_ROUTER).swapExactTokensForTokensSupportingFeeOnTransferTokens(
            1 ether, 1, path, trader, block.timestamp
        );
        vm.stopPrank();

        vm.expectRevert(bytes("HS price moved this block"));
        HOLD_SAFE.getTokenAmountFromUSDT(MAX_STAKE_USDT);

        _nextBlock();
        uint256 quoteAfter = HOLD_SAFE.getTokenAmountFromUSDT(MAX_STAKE_USDT);
        assertGt(quoteBefore, 0);
        assertLt(quoteAfter, quoteBefore, "the 1 WBNB buy made HS dearer: fewer HS per USDT");
    }
}

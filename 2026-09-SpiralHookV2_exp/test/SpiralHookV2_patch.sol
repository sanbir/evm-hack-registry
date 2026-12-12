// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {SpiralExploiter, IPoolManager, IERC20, ISpiralHookV2} from "./SpiralHookV2_exp.sol";

// Patch verification for SpiralHookV2 (Sep 2026): same-block spot pump + borrow from rotating tx.origins.
//
// The fix (patch/fix.diff): the hook keeps one pool-wide `lastPoolSwapBlock`, stamped by afterSwap
// (external swaps) and by unlockCallback for the hook's own swapping actions, and borrow() reverts
// SwapInSameBlock() when the pool was swapped earlier in the same block. The per-origin
// lastSwapBlockOf fence is left as it was.
//
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled by patch/build-runtime.py
// with the verified contract's settings and its linked SpiralLibV2, immutables carried over from the
// deployed code (the script first checks that the unpatched source reproduces the deployed runtime).
// The exploit contract's CREATE address holds a little mainnet ETH on the fork, so ETH is measured as
// a balance delta.
//
// Run offline: _shared/run_poc.sh 2026-09-SpiralHookV2_exp -vv

interface ISpiralHookV2Ext {
    function totalOutstandingDebt() external view returns (uint256);
    function totalCollateralLocked() external view returns (uint256);
    function spiralLongFromEth(uint256 targetLeverageX1e4, uint256 minSpiralExposureOut)
        external
        payable
        returns (uint256 positionId);
}

contract SpiralHookV2PatchTest is Test {
    IPoolManager constant PM = IPoolManager(0x000000000004444c5dc75cB358380D2e3dE08A90);
    IERC20 constant SPIRAL = IERC20(0x6a77E39240dA69Ea788e4cF93663D2c41EA4b12b);
    ISpiralHookV2 constant HOOK = ISpiralHookV2(0x1725577dC9B1ee2D95dB49c2193226471594aacc);
    ISpiralHookV2Ext constant HOOKX = ISpiralHookV2Ext(0x1725577dC9B1ee2D95dB49c2193226471594aacc);
    string constant PATCHED_RUNTIME = "patch/runtime/0x1725577dc9b1ee2d95db49c2193226471594aacc.hex";

    bytes4 constant SWAP_IN_SAME_BLOCK = bytes4(keccak256("SwapInSameBlock()")); // 0x003adfed

    uint256 constant PUMP_ETH = 54 ether;
    uint256[6] COLLATERAL = [
        uint256(26194701114956762271800),
        uint256(47692129493628870889046),
        uint256(26519137370015462073767),
        uint256(25799735239233127730276),
        uint256(7786470121408795247191),
        uint256(7067067990626460903703)
    ];

    SpiralExploiter exploiter;
    address pumperEOA = makeAddr("pumperEOA");

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 25974145); // same fork block as the PoC
        exploiter = new SpiralExploiter(PM, SPIRAL, HOOK);
        vm.label(address(HOOK), "SpiralHookV2");
    }

    function _applyPatch() internal {
        vm.etch(address(HOOK), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _pump() internal returns (uint256 spiralBought) {
        vm.deal(pumperEOA, PUMP_ETH);
        vm.prank(pumperEOA, pumperEOA);
        exploiter.pump{value: PUMP_ETH}();
        spiralBought = SPIRAL.balanceOf(address(exploiter));
    }

    function _borrower(uint256 i) internal returns (address) {
        return makeAddr(string.concat("borrowEOA", vm.toString(i)));
    }

    /// Control: on the original hook the six fresh origins pull 64.707 ETH (10.707 ETH net of the pump).
    function test_vulnerable_sixOriginsDrainLendingBook() public {
        uint256 bought = _pump();
        uint256 balBefore = address(exploiter).balance;
        uint256 total;
        for (uint256 i = 0; i < 6; i++) {
            address eoa = _borrower(i);
            vm.prank(eoa, eoa);
            (, uint256 ethOut) = exploiter.executeBorrow(COLLATERAL[i]);
            total += ethOut;
        }
        emit log_named_decimal_uint("vulnerable: SPIRAL bought by the pump", bought, 18);
        emit log_named_decimal_uint("vulnerable: ETH pulled by 6 borrows", total, 18);
        emit log_named_decimal_int("vulnerable: net profit", int256(total) - int256(PUMP_ETH), 18);
        assertEq(address(exploiter).balance - balBefore, total, "borrowed ETH reached the attack contract");
        assertGt(total, PUMP_ETH + 10 ether, "the pump pays for itself");
    }

    /// Patched: the same pump succeeds, but every same-block borrow reverts; no ETH leaves the book.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 bought = _pump();
        uint256 balBefore = address(exploiter).balance;
        uint256 pmEthBefore = address(PM).balance;
        uint256 debtBefore = HOOKX.totalOutstandingDebt();
        uint256 collBefore = HOOKX.totalCollateralLocked();

        for (uint256 i = 0; i < 6; i++) {
            address eoa = _borrower(i);
            assertEq(HOOK.lastSwapBlockOf(eoa), 0, "fresh origin still passes the per-origin check");
            vm.prank(eoa, eoa);
            vm.expectRevert(SWAP_IN_SAME_BLOCK);
            exploiter.executeBorrow(COLLATERAL[i]);
        }

        emit log_named_decimal_uint("patched: SPIRAL bought by the pump", bought, 18);
        emit log_named_decimal_uint("patched: ETH received by the attack contract", address(exploiter).balance - balBefore, 18);
        assertEq(address(exploiter).balance, balBefore, "no ETH borrowed");
        assertEq(SPIRAL.balanceOf(address(exploiter)), bought, "collateral never left the attacker");
        assertEq(address(PM).balance, pmEthBefore, "no ETH left the pool's liquidity bands");
        assertEq(HOOKX.totalOutstandingDebt(), debtBefore, "no debt booked");
        assertEq(HOOKX.totalCollateralLocked(), collBefore, "no collateral booked");
    }

    /// Patched: honest borrows still work, several in one block, when nobody swapped in that block.
    function test_patched_honestBorrowsStillWork() public {
        _applyPatch();
        uint256 debtBefore = HOOKX.totalOutstandingDebt();
        uint256 totalOut;
        for (uint256 i = 0; i < 2; i++) {
            address user = makeAddr(string.concat("honest", vm.toString(i)));
            deal(address(SPIRAL), user, 10_000e18);
            vm.startPrank(user, user);
            SPIRAL.approve(address(HOOK), 10_000e18);
            (, uint256 ethOut) = HOOK.borrow(10_000e18, 0);
            vm.stopPrank();
            emit log_named_decimal_uint("patched: honest borrow ETH out for 10,000 SPIRAL", ethOut, 18);
            assertGt(ethOut, 0, "borrow pays ETH");
            assertEq(user.balance, ethOut, "ETH reached the borrower");
            assertEq(SPIRAL.balanceOf(user), 0, "collateral locked");
            totalOut += ethOut;
        }
        assertGt(HOOKX.totalOutstandingDebt(), debtBefore + totalOut, "debt (incl. fee) booked for both");
    }

    /// Patched: a swap only fences borrows for the rest of its own block.
    function test_patched_borrowAllowedInLaterBlock() public {
        _applyPatch();
        address trader = makeAddr("trader");
        vm.deal(trader, 1 ether);
        vm.prank(trader, trader);
        exploiter.pump{value: 1 ether}(); // an ordinary 1 ETH buy

        address user = makeAddr("honestLater");
        deal(address(SPIRAL), user, 10_000e18);
        vm.startPrank(user, user);
        SPIRAL.approve(address(HOOK), 10_000e18);
        vm.expectRevert(SWAP_IN_SAME_BLOCK);
        HOOK.borrow(10_000e18, 0);
        vm.stopPrank();

        vm.roll(block.number + 1);
        vm.prank(user, user);
        (, uint256 ethOut) = HOOK.borrow(10_000e18, 0);
        emit log_named_decimal_uint("patched: borrow one block after a swap, ETH out", ethOut, 18);
        assertGt(ethOut, 0, "borrow works in the next block");
    }

    /// Patched: a hook-internal buy (spiralLongFromEth, which skips afterSwap) also fences borrows.
    /// anvil_state.json only holds the storage the PoC touched, so lpMinSqrtPriceX96 (slot 11, the
    /// INIT_BUY swap's price limit) reads 0 and every long reverts PriceLimitOutOfBounds; set it to the
    /// lowest valid V4 limit so the long can run. (On the original code the same long followed by this
    /// borrow pays 0.97 ETH for 10,000 SPIRAL instead of 0.44: the long pumps the spot too.)
    function test_patched_internalSwapAlsoFencesBorrow() public {
        _applyPatch();
        vm.store(address(HOOK), bytes32(uint256(11)), bytes32(uint256(4295128740))); // MIN_SQRT_PRICE + 1
        uint256 debtBefore = HOOKX.totalOutstandingDebt();
        address longer = makeAddr("longer");
        vm.deal(longer, 5 ether);
        vm.prank(longer, longer);
        HOOKX.spiralLongFromEth{value: 5 ether}(15_000, 0); // 1.5x long: the hook buys SPIRAL itself
        assertGt(HOOKX.totalOutstandingDebt(), debtBefore, "the leveraged long opened");

        address user = makeAddr("borrowerAfterLong");
        deal(address(SPIRAL), user, 10_000e18);
        vm.startPrank(user, user);
        SPIRAL.approve(address(HOOK), 10_000e18);
        vm.expectRevert(SWAP_IN_SAME_BLOCK);
        HOOK.borrow(10_000e18, 0);
        vm.stopPrank();
    }
}

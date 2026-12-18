// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "./BiFi_exp.sol";

// Patch verification for the BiFi USDT idle-gap interest drain (Oct 2026).
//
// The fix (patch/fix.diff): UsdtHandlerDataStorage.setEXR(), the call that commits every interest
// update, now also moves the action EXR up to the new global EXR and clears inactiveActionDelta.
// The block's first action still accrues the whole idle gap, at the totals in force before that
// action; every later action in the same block starts from the accrued index with a gap of 0, so
// moving utilization inside the block no longer reprices the idle gap.
//
// The patched runtime in patch/runtime/<address>.hex is the patched verified source compiled with
// the on-chain settings (built by crypto-training's scripts/build-poc-patch.mjs); it is the same code
// the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-10-BiFi_exp --match-path test/BiFi_patch.sol -vv

interface IBiFiDataStorage {
    function getLastUpdatedBlock() external view returns (uint256);
    function getInactiveActionDelta() external view returns (uint256);
    function getGlobalEXR() external view returns (uint256, uint256);
    function getActionEXR() external view returns (uint256, uint256);
    function depositTotalAmount() external view returns (uint256);
    function borrowTotalAmount() external view returns (uint256);
    function getUserIntraDepositAmount(address user) external view returns (uint256);
}

interface IBiFiInterestModel {
    function getSIRandBIR(uint256 totalDepositAmount, uint256 totalBorrowAmount) external view returns (uint256, uint256);
    function blocksPerYear() external view returns (uint256);
}

contract BiFiPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xfdc7d058bede981ea865fb64d06382a2206a1c42.hex";
    IBiFiDataStorage constant STORE = IBiFiDataStorage(DATA_STORAGE);
    IBiFiInterestModel constant MODEL = IBiFiInterestModel(INTEREST_MODEL);
    uint256 constant GAP = 264_060;

    function setUp() public {
        // same fork point as test/BiFi_exp.sol (parent block, rolled to the profit block),
        // served offline from anvil_state.json by _shared/run_poc.sh
        vm.createSelectFork("http://127.0.0.1:8545", 26_210_254);
        vm.roll(26_210_256);
        vm.label(BIFI_USDT, "UsdtHandlerProxy");
        vm.label(DATA_STORAGE, "UsdtHandlerDataStorage");
        vm.label(INTEREST_MODEL, "interestModel");
    }

    function _applyPatch() internal {
        vm.etch(DATA_STORAGE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack() internal returns (uint256 wethOut, uint256 marketUsdtBefore, uint256 marketUsdtAfter) {
        assertEq(block.number - STORE.getLastUpdatedBlock(), GAP, "idle gap");
        marketUsdtBefore = IERC20(USDT_ADDR).balanceOf(BIFI_USDT);
        BiFiExploiter exploiter = new BiFiExploiter();
        wethOut = exploiter.attack();
        marketUsdtAfter = IERC20(USDT_ADDR).balanceOf(BIFI_USDT);
    }

    /// Control: the original data storage lets the same attack drain the USDT market.
    function test_vulnerable_exploitDrainsUsdtMarket() public {
        (uint256 wethOut, uint256 beforeBal, uint256 afterBal) = _attack();
        emit log_named_decimal_uint("vulnerable: WETH profit", wethOut, 18);
        emit log_named_decimal_uint("vulnerable: USDT market lost", beforeBal - afterBal, 6);
        assertGt(wethOut, 67 ether, "vulnerable market should be drained");
        assertGt(beforeBal - afterBal, 165_000e6, "market loses ~165.6k USDT");
    }

    /// The patched data storage: the same attack, same calls, same block, gains nothing.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (uint256 wethOut, uint256 beforeBal, uint256 afterBal) = _attack();
        emit log_named_decimal_uint("patched: WETH out", wethOut, 18);
        emit log_named_decimal_uint("patched: USDT market before", beforeBal, 6);
        emit log_named_decimal_uint("patched: USDT market after", afterBal, 6);
        // what is left is unified->6-decimal conversion dust from the ten deposits, not interest
        assertLt(beforeBal - afterBal, 10, "market loses at most 10 micro-USDT of rounding dust");
        assertLt(wethOut, 1e10, "no profit: dust only");
    }

    /// The patched market still accrues interest: the block's first action accrues the whole idle gap
    /// at the pre-action rate, later same-block actions do not reprice it, and the next block accrues
    /// one block of interest. An honest depositor gets their USDT back.
    function test_patched_idleGapAccruesOnceAtPreActionRate() public {
        _applyPatch();
        address alice = _funded("alice", 1_000_000e6);
        address bob = _funded("bob", 3_000_000e6);

        (uint256 gD1, uint256 gB1) = _firstActionAccruesGapOnce(alice);
        _sameBlockDoesNotReprice(alice, bob, gD1, gB1);
        _nextBlockAccruesAndWithdraws(alice, gD1);
    }

    function _funded(string memory name, uint256 amount) internal returns (address user) {
        user = makeAddr(name);
        deal(USDT_ADDR, user, amount);
        vm.prank(user);
        TransferHelper.safeApprove(USDT_ADDR, BIFI_USDT, type(uint256).max);
    }

    /// 1. alice's deposit is the block's first action: the gap is accrued once, at the totals before it
    function _firstActionAccruesGapOnce(address alice) internal returns (uint256 gD1, uint256 gB1) {
        (uint256 gD0, uint256 gB0) = STORE.getGlobalEXR();
        (uint256 sir, uint256 bir) = MODEL.getSIRandBIR(STORE.depositTotalAmount(), STORE.borrowTotalAmount());
        uint256 bpy = MODEL.blocksPerYear();
        uint256 expD = ((sir / bpy) * GAP + 1e18) * gD0 / 1e18;
        uint256 expB = ((bir / bpy) * GAP + 1e18) * gB0 / 1e18;

        vm.prank(alice);
        IBiFiHandler(BIFI_USDT).deposit(1_000_000e18, false);
        (gD1, gB1) = STORE.getGlobalEXR();
        emit log_named_decimal_uint("deposit EXR before the gap", gD0, 18);
        emit log_named_decimal_uint("deposit EXR after the gap ", gD1, 18);
        assertEq(gD1, expD, "deposit index accrued the idle gap at the pre-action SIR");
        assertEq(gB1, expB, "borrow index accrued the idle gap at the pre-action BIR");
        assertGt(gD1, gD0, "deposit interest accrued");
        assertEq(STORE.getInactiveActionDelta(), 0, "gap consumed");
        (uint256 aD, uint256 aB) = STORE.getActionEXR();
        assertEq(aD, gD1, "action EXR moved to the accrued index");
        assertEq(aB, gB1, "action EXR moved to the accrued index");
        assertEq(STORE.getUserIntraDepositAmount(alice), 1_000_000e18, "alice credited");
    }

    /// 2. same block: bob deposits and borrows, utilization jumps, the index does not move
    function _sameBlockDoesNotReprice(address alice, address bob, uint256 gD1, uint256 gB1) internal {
        vm.startPrank(bob);
        IBiFiHandler(BIFI_USDT).deposit(3_000_000e18, false);
        IBiFiHandler(BIFI_USDT).borrow(1_000_000e18, false);
        vm.stopPrank();
        vm.prank(alice);
        IBiFiHandler(BIFI_USDT).deposit(0, false); // re-applies interest to alice
        (uint256 gD2, uint256 gB2) = STORE.getGlobalEXR();
        assertEq(gD2, gD1, "same-block utilization change does not reprice the idle gap");
        assertEq(gB2, gB1, "same-block utilization change does not reprice the idle gap");
        assertEq(STORE.getUserIntraDepositAmount(alice), 1_000_000e18, "no extra same-block interest");
    }

    /// 3. next block: one block of interest at the new rate; alice withdraws her deposit plus it
    function _nextBlockAccruesAndWithdraws(address alice, uint256 gD1) internal {
        vm.roll(block.number + 1);
        uint256 aliceBefore = IERC20(USDT_ADDR).balanceOf(alice);
        vm.prank(alice);
        IBiFiHandler(BIFI_USDT).withdraw(2_000_000e18, false); // capped to her balance
        uint256 got = IERC20(USDT_ADDR).balanceOf(alice) - aliceBefore;
        emit log_named_decimal_uint("alice withdrew (USDT)", got, 6);
        assertGe(got, 1_000_000e6, "honest depositor gets the deposit back");
        assertLt(got, 1_000_001e6, "plus at most one block of interest");
        (uint256 gD3,) = STORE.getGlobalEXR();
        assertGt(gD3, gD1, "the next block accrues again");
        assertEq(STORE.getInactiveActionDelta(), 0, "gap consumed again");
    }
}

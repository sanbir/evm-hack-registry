// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {ContractTest} from "./0vix_exp.sol";

// Patch verification for the 0VIX (April 2023) vGHST oracle manipulation.
//
// The fix (patch/fix.diff): the VGHSTOracle price adapter no longer forwards
// vGHST.convertVGHST(1e18) as-is. It caps the reported GHST-per-vGHST rate at the
// rate snapshotted at the adapter's deployment (block 40,442,389) grown by at most
// 5% a year, so a GHST donation into vGHST can no longer inflate the ovGHST price.
// The patched runtime in patch/runtime/<address>.hex is built by crypto-training's
// scripts/build-poc-patch.mjs from patch/src/... with the on-chain compiler settings;
// it is the same code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2023-04-0vix_exp --match-path test/0vix_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function approve(address, uint256) external returns (bool);
}

interface IFeed {
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80);
}

interface IPriceOracle {
    function getUnderlyingPrice(address oToken) external view returns (uint256);
}

interface IVGHSTLike {
    function convertVGHST(uint256) external view returns (uint256);
    function enter(uint256) external returns (uint256);
    function balanceOf(address) external view returns (uint256);
}

interface IOToken {
    function mint(uint256) external returns (uint256);
    function borrow(uint256) external returns (uint256);
    function borrowBalanceStored(address) external view returns (uint256);
}

interface IComptrollerLike {
    function enterMarkets(address[] calldata) external returns (uint256[] memory);
}

contract ZeroVixPatchTest is Test {
    address constant VGHST_ORACLE = 0x738FE8A918d5e43B705FC5127450e2300f7b08Ab;
    string constant PATCHED_RUNTIME = "patch/runtime/0x738fe8a918d5e43b705fc5127450e2300f7b08ab.hex";

    IPriceOracle constant ORACLE = IPriceOracle(0x1c312b14c129EabC4796b0165A2c470b659E5f01);
    IVGHSTLike constant VGHST = IVGHSTLike(0x51195e21BDaE8722B29919db56d95Ef51FaecA6C);
    IERC20Like constant GHST = IERC20Like(0x385Eeac5cB85A38A9a07A70c73e0a3271CfB54A7);
    IERC20Like constant USDC = IERC20Like(0x2791Bca1f2de4661ED88A30C99A7a9449Aa84174);
    address constant OVGHST = 0xE053A4014b50666ED388ab8CbB18D5834de0aB12;
    address constant OUSDC = 0xEBb865Bf286e6eA8aBf5ac97e1b56A76530F3fBe;
    IComptrollerLike constant UNITROLLER = IComptrollerLike(0x8849f1a0cB6b5D6076aB150546EddEe193754F1C);

    uint256 constant DONATION = 1_656_000 * 1e18; // what the attacker donated

    ContractTest attacker;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8549", 42_054_768);
        // The PoC's attack contract (test/0vix_exp.sol), deployed as a separate attacker.
        // Deployed here so the attack itself runs within the fork's 30M block gas limit.
        attacker = new ContractTest{salt: bytes32(uint256(0x0f1c))}();
    }

    function _applyPatch() internal {
        vm.etch(VGHST_ORACLE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _feedAnswer() internal view returns (int256 answer) {
        (, answer,,,) = IFeed(VGHST_ORACLE).latestRoundData();
    }

    /// Control: on the original adapter the attack nets ~1.45M USDC.
    function test_vulnerable_exploitDrainsPool() public {
        uint256 oUsdcCashBefore = USDC.balanceOf(OUSDC);
        // The PoC's attack needs ~26.5M gas when it is the test contract itself; called from
        // here it runs out of the fork's 30M block gas limit, so gas metering is paused.
        vm.pauseGasMetering();
        attacker.testExploit();
        uint256 profit = USDC.balanceOf(address(attacker));
        emit log_named_decimal_uint("vulnerable: attacker USDC", profit, 6);
        emit log_named_decimal_uint("vulnerable: oUSDC cash before", oUsdcCashBefore, 6);
        emit log_named_decimal_uint("vulnerable: oUSDC cash after", USDC.balanceOf(OUSDC), 6);
        assertGt(profit, 1_400_000 * 1e6, "the vulnerable oracle lets the attack drain 0VIX");
    }

    /// The patched adapter: the same attack transaction reverts and nothing leaves 0VIX.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 oUsdcCashBefore = USDC.balanceOf(OUSDC);
        uint256 ovGhstCashBefore = IERC20Like(address(VGHST)).balanceOf(OVGHST);
        emit log_named_decimal_uint("patched: oUSDC cash before", oUsdcCashBefore, 6);
        vm.pauseGasMetering(); // same as the control
        // Every liquidateBorrow() is rejected (INSUFFICIENT_SHORTFALL), so the attacker never
        // seizes the USDC it needs and cannot repay the Balancer flash loan.
        vm.expectRevert(bytes("ERC20: transfer amount exceeds balance"));
        attacker.testExploit();
        emit log_named_decimal_uint("patched: attacker USDC", USDC.balanceOf(address(attacker)), 6);
        emit log_named_decimal_uint("patched: oUSDC cash after", USDC.balanceOf(OUSDC), 6);
        assertEq(USDC.balanceOf(address(attacker)), 0, "attacker gains nothing");
        assertEq(USDC.balanceOf(OUSDC), oUsdcCashBefore, "oUSDC keeps its USDC");
        assertEq(IERC20Like(address(VGHST)).balanceOf(OVGHST), ovGhstCashBefore, "ovGHST keeps its vGHST");
    }

    /// The patched ovGHST price ignores the donation (the original jumps ~72%).
    function test_patched_donationDoesNotMovePrice() public {
        deal(address(GHST), address(this), DONATION);

        uint256 snap = vm.snapshot();
        uint256 vulnBefore = ORACLE.getUnderlyingPrice(OVGHST);
        GHST.transfer(address(VGHST), DONATION);
        uint256 vulnAfter = ORACLE.getUnderlyingPrice(OVGHST);
        vm.revertTo(snap);

        _applyPatch();
        uint256 patchedBefore = ORACLE.getUnderlyingPrice(OVGHST);
        GHST.transfer(address(VGHST), DONATION);
        uint256 patchedAfter = ORACLE.getUnderlyingPrice(OVGHST);

        emit log_named_decimal_uint("vulnerable ovGHST price before donation", vulnBefore, 18);
        emit log_named_decimal_uint("vulnerable ovGHST price after donation ", vulnAfter, 18);
        emit log_named_decimal_uint("patched ovGHST price before donation   ", patchedBefore, 18);
        emit log_named_decimal_uint("patched ovGHST price after donation    ", patchedAfter, 18);

        assertGt(vulnAfter, (vulnBefore * 170) / 100, "control: donation inflates the original price ~72%");
        assertEq(patchedBefore, vulnBefore, "no donation: patched price equals the original");
        assertLt(patchedAfter, (patchedBefore * 10_100) / 10_000, "patched price moves < 1% after the donation");
    }

    /// Honest use is unchanged: the adapter reports the same answer as before, and a
    /// user can still post USDC collateral and borrow vGHST through 0VIX.
    function test_patched_honestPriceAndBorrowStillWork() public {
        int256 originalAnswer = _feedAnswer();
        _applyPatch();
        assertEq(_feedAnswer(), originalAnswer, "honest rate below the cap is passed through unchanged");

        address alice = makeAddr("alice");
        deal(address(USDC), alice, 100_000 * 1e6);
        vm.startPrank(alice);
        USDC.approve(OUSDC, type(uint256).max);
        assertEq(IOToken(OUSDC).mint(100_000 * 1e6), 0, "mint oUSDC");
        address[] memory markets = new address[](1);
        markets[0] = OUSDC;
        UNITROLLER.enterMarkets(markets);
        assertEq(IOToken(OVGHST).borrow(10_000 * 1e18), 0, "borrow vGHST");
        vm.stopPrank();
        assertEq(VGHST.balanceOf(alice), 10_000 * 1e18, "alice received the vGHST");
        assertEq(IOToken(OVGHST).borrowBalanceStored(alice), 10_000 * 1e18, "debt recorded");
    }
}

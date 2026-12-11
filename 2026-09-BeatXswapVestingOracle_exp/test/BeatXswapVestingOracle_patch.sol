// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

// Patch verification for the BeatXswap LiquidityVestingConvert slot0-oracle exploit (Sep 2026).
//
// The fix (patch/fix.diff): _calculateQuote() in both converters compares the pool's slot0
// tick with its 30-minute TWAP tick (observe()) and reverts with PriceDeviatesFromTwap when
// they differ by more than 100 ticks (~1%). The patched runtimes in patch/runtime/<address>.hex
// are the patched sources (patch/src/...) compiled with the on-chain contracts' exact compiler
// settings; they are built by crypto-training's scripts/build-poc-patch.mjs and are the same
// code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-09-BeatXswapVestingOracle_exp --match-path test/BeatXswapVestingOracle_patch.sol -vv

import "forge-std/Test.sol";
import {IERC20} from "forge-std/interfaces/IERC20.sol";
// The PoC's own attack contract (BeatXswapExploit) and address constants, unchanged.
import {
    BeatXswapExploit,
    ATTACKER,
    VEST_UNLIMITED,
    VEST_ONCE,
    BTX,
    USDT,
    POOL_ORACLE,
    FORK_BLOCK,
    USDT_FLASH,
    BTX_FLASH
} from "./BeatXswapVestingOracle_exp.sol";

interface IOraclePool {
    function slot0() external view returns (uint160 sqrtPriceX96, int24 tick, uint16, uint16, uint16, uint32, bool);
    function increaseObservationCardinalityNext(uint16 observationCardinalityNext) external;
}

interface IConvertUnlimited {
    function deposit(uint256 usdtAmount) external;
    function getUserVestingIds(address user) external view returns (uint256[] memory);
}

interface IConvertOnce {
    function deposit(uint256 usdtAmount) external;
    function hasDeposited(address user) external view returns (bool);
}

contract BeatXswapVestingOraclePatchTest is Test {
    string constant PATCHED_UNLIMITED = "patch/runtime/0x1e647faadb05f2124bfccfc003edc06d1a90bf5d.hex";
    string constant PATCHED_ONCE = "patch/runtime/0x9a7a92240fbac4030b65a6e61239928d6bcc716f.hex";
    bytes4 constant PRICE_DEVIATES = bytes4(keccak256("PriceDeviatesFromTwap()"));

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", FORK_BLOCK);
        vm.label(VEST_UNLIMITED, "LiquidityVestingConvert");
        vm.label(VEST_ONCE, "LiquidityVestingConvertOnce");
        vm.label(POOL_ORACLE, "PancakeV3 BTX/USDT 0.01% (oracle)");
    }

    function _applyPatch() internal {
        vm.etch(VEST_UNLIMITED, vm.parseBytes(vm.trim(vm.readFile(PATCHED_UNLIMITED))));
        vm.etch(VEST_ONCE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_ONCE))));
    }

    function _vestingBtx() internal view returns (uint256) {
        return IERC20(BTX).balanceOf(VEST_UNLIMITED) + IERC20(BTX).balanceOf(VEST_ONCE);
    }

    /// Same setup as testExploit in BeatXswapVestingOracle_exp.sol: deploy the PoC's exploit,
    /// seed it with the same 15k USDT + 150k BTX, call attack() as the attacker.
    function _deployExploit() internal returns (BeatXswapExploit exploit) {
        exploit = new BeatXswapExploit(ATTACKER);
        deal(USDT, address(exploit), USDT_FLASH);
        deal(BTX, address(exploit), BTX_FLASH);
    }

    /// BTX that `usdtIn` buys at the pool's current slot0 price (USDT is token0).
    function _btxAtSpot(uint256 usdtIn) internal view returns (uint256) {
        (uint160 sqrtP,,,,,,) = IOraclePool(POOL_ORACLE).slot0();
        uint256 priceX96 = (uint256(sqrtP) * uint256(sqrtP)) >> 96;
        return (usdtIn * priceX96) >> 96;
    }

    /// Control: the original converters spend protocol BTX at the dumped price.
    function test_vulnerable_exploitDrainsVestingBtx() public {
        uint256 before = _vestingBtx();
        uint256 fairBtx = _btxAtSpot(2_500 ether + 500 ether); // LP legs of the two deposits, pre-dump price
        BeatXswapExploit exploit = _deployExploit();
        vm.prank(ATTACKER);
        exploit.attack();
        uint256 drained = before - _vestingBtx();
        emit log_named_decimal_uint("vulnerable: BTX the same 3,000 USDT of LP legs cost at the pre-dump price", fairBtx, 18);
        emit log_named_decimal_uint("vulnerable: BTX that left the converters", drained, 18);
        emit log_named_decimal_uint("vulnerable: attacker USDT", IERC20(USDT).balanceOf(ATTACKER), 18);
        assertGt(drained, (fairBtx * 18) / 10, "converters should spend ~1.9x the fair BTX");
    }

    /// The patched converters: the same attack reverts; no BTX leaves either converter.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 btxU = IERC20(BTX).balanceOf(VEST_UNLIMITED);
        uint256 btxO = IERC20(BTX).balanceOf(VEST_ONCE);
        (, int24 tickBefore,,,,,) = IOraclePool(POOL_ORACLE).slot0();
        BeatXswapExploit exploit = _deployExploit();

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("OLD"));
        exploit.attack();

        (, int24 tickAfter,,,,,) = IOraclePool(POOL_ORACLE).slot0();
        emit log_named_decimal_uint("patched: unlimited converter BTX", IERC20(BTX).balanceOf(VEST_UNLIMITED), 18);
        emit log_named_decimal_uint("patched: one-time converter BTX", IERC20(BTX).balanceOf(VEST_ONCE), 18);
        assertEq(IERC20(BTX).balanceOf(VEST_UNLIMITED), btxU, "unlimited converter keeps its BTX");
        assertEq(IERC20(BTX).balanceOf(VEST_ONCE), btxO, "one-time converter keeps its BTX");
        assertEq(IERC20(USDT).balanceOf(ATTACKER), 0, "attacker gains nothing");
        assertEq(tickAfter, tickBefore, "the dump is rolled back with the deposit");
        assertEq(IConvertUnlimited(VEST_UNLIMITED).getUserVestingIds(address(exploit)).length, 0, "no vesting record");
        assertFalse(IConvertOnce(VEST_ONCE).hasDeposited(address(exploit)), "no one-time deposit");
    }

    /// With a longer observation history (anyone can raise the pool's cardinality), observe()
    /// succeeds and the deviation bound itself rejects the dumped tick.
    function test_patched_deviationGuardWithObservationHistory() public {
        _applyPatch();
        IOraclePool(POOL_ORACLE).increaseObservationCardinalityNext(10);
        uint256 before = _vestingBtx();
        BeatXswapExploit exploit = _deployExploit();

        vm.prank(ATTACKER);
        vm.expectRevert(PRICE_DEVIATES);
        exploit.attack();

        assertEq(_vestingBtx(), before, "converters keep their BTX");
        assertEq(IERC20(USDT).balanceOf(ATTACKER), 0, "attacker gains nothing");
    }

    /// Honest deposits on an undisturbed pool still work at the fair price on both converters.
    function test_patched_honestDepositsStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");

        // Unlimited converter: 10,000 USDT, 2,500 USDT of it into the LP.
        uint256 expectedBtx = _btxAtSpot(2_500 ether);
        deal(USDT, alice, 10_000 ether);
        uint256 btxBefore = IERC20(BTX).balanceOf(VEST_UNLIMITED);
        vm.startPrank(alice);
        IERC20(USDT).approve(VEST_UNLIMITED, type(uint256).max);
        IConvertUnlimited(VEST_UNLIMITED).deposit(10_000 ether);
        vm.stopPrank();
        uint256 spent = btxBefore - IERC20(BTX).balanceOf(VEST_UNLIMITED);
        emit log_named_decimal_uint("patched: BTX paired with alice's 2,500 USDT", spent, 18);
        emit log_named_decimal_uint("patched: BTX 2,500 USDT buys at slot0", expectedBtx, 18);
        assertEq(IConvertUnlimited(VEST_UNLIMITED).getUserVestingIds(alice).length, 1, "vesting record created");
        assertApproxEqRel(spent, expectedBtx, 0.03e18, "LP sized at the fair price");

        // The deposit's own mint wrote the pool's single observation; 30 minutes later the
        // one-time converter has a full TWAP window again.
        vm.warp(block.timestamp + 1_801);
        vm.roll(block.number + 600);
        deal(USDT, bob, 2_000 ether);
        btxBefore = IERC20(BTX).balanceOf(VEST_ONCE);
        vm.startPrank(bob);
        IERC20(USDT).approve(VEST_ONCE, type(uint256).max);
        IConvertOnce(VEST_ONCE).deposit(2_000 ether);
        vm.stopPrank();
        spent = btxBefore - IERC20(BTX).balanceOf(VEST_ONCE);
        emit log_named_decimal_uint("patched: BTX paired with bob's 500 USDT", spent, 18);
        assertTrue(IConvertOnce(VEST_ONCE).hasDeposited(bob), "one-time deposit recorded");
        assertApproxEqRel(spent, _btxAtSpot(500 ether), 0.03e18, "LP sized at the fair price");
    }
}

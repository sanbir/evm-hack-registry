// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.15;

import "forge-std/Test.sol";

// Patch verification for the BoostHook leveraged-long exploit (Ethereum, May 2026).
//
// The fix (patch/fix.diff): openLong() now requires the new position to be at or above
// LIQUIDATION_HEALTH_BPS (105%) when its PERP holding is valued at the hook's own
// 300-second TWAP mark, the same health test _scanAndLiquidate() applies. A leveraged
// buy executed at a same-transaction manipulated spot price fails that test and the
// open reverts with UnhealthyOpen(). The patched runtime in patch/runtime/<address>.hex
// is the patched source (patch/src/...) compiled with the on-chain contract's exact
// compiler settings, immutables carried over; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in
// "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-05-BoostHook_exp --match-path test/BoostHook_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
}

interface IBoostHookLike {
    struct Position {
        address owner;
        uint256 collateralETH;
        uint256 debtETH;
        uint256 holdingTOKEN;
        uint160 openSqrtPriceX96;
        uint8 leverage;
        uint64 openedAtBlock;
        uint128 realizedETHOut;
    }

    function totalBadDebtETH() external view returns (uint256);
    function totalDebtETH() external view returns (uint256);
    function nextPositionId() external view returns (uint256);
    function openIdsLength() external view returns (uint256);
    function getTwapTick(uint32 secondsAgo) external view returns (int24 tick, bool ok);
    function openLong(uint256 leverage, uint256 minHoldingOut, uint256 deadline)
        external
        payable
        returns (uint256 positionId, uint256 holdingOut);
    function close(uint256 positionId, uint256 sellBps, uint256 minEthOut, uint256 deadline)
        external
        returns (uint256 returnedETH, uint256 actualTokenSold);
    function positions(uint256 id) external view returns (Position memory);
    function claimable(address user) external view returns (uint256);
    function claim() external returns (uint256);
}

struct PoolKeyLike {
    address currency0;
    address currency1;
    uint24 fee;
    int24 tickSpacing;
    address hooks;
}

interface ISwapRouterLike {
    function buy(PoolKeyLike calldata key, uint256 minOut) external payable returns (int256 delta);
}

contract BoostHookPatchTest is Test {
    address constant ATTACKER = 0xB0A019Dd22c363e82fA4f96AE1E4b993341f5104;
    address constant ATTACK_CONTRACT = 0xB64bFf7B5199aBCBb98fEe2Bf4014265fcA85a6D;
    address constant BOOST_HOOK = 0x3DB1ebB71C735980D12422f153987d89f4d7EacC;
    address constant WETH = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant MORPHO = 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb;
    address constant PERP = 0x6C6bE583c45075A5A3dA03f81c2874607AC111F8;
    address constant ROUTER = 0x9c65d15a671d814ef7bE25418fD46139E7366c07; // swap router used by the attack

    IBoostHookLike constant HOOK = IBoostHookLike(BOOST_HOOK);

    // Historical attack tx input (from test/BoostHook_exp.sol): Morpho flash 120 WETH,
    // pump PERP, openLong x 9, dump.
    bytes constant ATTACK_CALLDATA =
        hex"ea769582"
        hex"000000000000000000000000bbbbbbbbbb9cc5e90e3b3af64bdaf62c37eeffcb"
        hex"000000000000000000000000c02aaa39b223fe8d0a0e5c4f27ead9083c756cc2"
        hex"0000000000000000000000000000000000000000000000068155a43676e00000"
        hex"0000000000000000000000003db1ebb71c735980d12422f153987d89f4d7eacc"
        hex"0000000000000000000000000000000000000000000000056bc75e2d63100000"
        hex"0000000000000000000000000000000000000000000000001bc16d674ec80000"
        hex"0000000000000000000000006c6be583c45075a5a3da03f81c2874607ac111f8"
        hex"0000000000000000000000009c65d15a671d814ef7be25418fd46139e7366c07"
        hex"0000000000000000000000000000000000000000000000000000000000000009";

    uint256 constant FORK_BLOCK = 25_080_847;
    string constant PATCHED_RUNTIME = "patch/runtime/0x3db1ebb71c735980d12422f153987d89f4d7eacc.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", FORK_BLOCK);
        vm.label(BOOST_HOOK, "BoostHook");
        vm.label(ATTACK_CONTRACT, "AttackContract");
        vm.label(MORPHO, "Morpho");
    }

    function _applyPatch() internal {
        vm.etch(BOOST_HOOK, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _attack() internal returns (bool ok, bytes memory ret) {
        vm.startPrank(ATTACKER, ATTACKER);
        (ok, ret) = ATTACK_CONTRACT.call(ATTACK_CALLDATA);
        vm.stopPrank();
    }

    /// Control: on the original code the attack profits and leaves the bands with bad debt.
    function test_vulnerable_exploitLeavesBadDebt() public {
        uint256 wethBefore = IERC20Like(WETH).balanceOf(ATTACKER);
        uint256 badDebtBefore = HOOK.totalBadDebtETH();

        (bool ok, bytes memory ret) = _attack();
        require(ok, string(ret));

        uint256 profit = IERC20Like(WETH).balanceOf(ATTACKER) - wethBefore;
        uint256 badDebtAfter = HOOK.totalBadDebtETH();
        emit log_named_decimal_uint("vulnerable: attacker WETH profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: new bad debt", badDebtAfter - badDebtBefore, 18);
        emit log_named_decimal_uint("vulnerable: totalDebtETH after", HOOK.totalDebtETH(), 18);
        assertGt(profit, 20 ether, "vulnerable hook should be exploited");
        assertGt(badDebtAfter - badDebtBefore, 30 ether, "vulnerable hook should realize bad debt");
    }

    /// The patched hook: the same attack reverts at its first openLong(); no profit, no new debt.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 wethBefore = IERC20Like(WETH).balanceOf(ATTACKER);
        uint256 badDebtBefore = HOOK.totalBadDebtETH();
        uint256 debtBefore = HOOK.totalDebtETH();
        uint256 nextIdBefore = HOOK.nextPositionId();
        uint256 hookEthBefore = BOOST_HOOK.balance;

        (bool ok, bytes memory ret) = _attack();
        assertFalse(ok, "patched: the attack must revert");
        emit log_named_bytes("patched: revert data", ret);
        assertEq(bytes4(ret), bytes4(keccak256("UnhealthyOpen()")), "reverts with UnhealthyOpen()");

        emit log_named_decimal_uint("patched: attacker WETH change", IERC20Like(WETH).balanceOf(ATTACKER) - wethBefore, 18);
        emit log_named_decimal_uint("patched: totalBadDebtETH", HOOK.totalBadDebtETH(), 18);
        emit log_named_decimal_uint("patched: totalDebtETH", HOOK.totalDebtETH(), 18);
        assertEq(IERC20Like(WETH).balanceOf(ATTACKER), wethBefore, "attacker must not profit");
        assertEq(HOOK.totalBadDebtETH(), badDebtBefore, "no new bad debt");
        assertEq(HOOK.totalDebtETH(), debtBefore, "no new debt");
        assertEq(HOOK.nextPositionId(), nextIdBefore, "no position opened");
        assertEq(BOOST_HOOK.balance, hookEthBefore, "hook keeps its ETH");
    }

    /// The patched check itself: a 5x open right after a same-transaction PERP pump
    /// (a plain buy through the swap router the attacker used) reverts with
    /// UnhealthyOpen(). test_patched_honestOpenAndClose shows the same kind of open
    /// succeeding without the pump.
    function test_patched_openAfterPumpReverts() public {
        _applyPatch();
        PoolKeyLike memory key = PoolKeyLike(address(0), PERP, 0, 60, BOOST_HOOK);
        address whale = makeAddr("whale");
        vm.deal(whale, 50 ether);
        (int24 twapBefore,) = HOOK.getTwapTick(300);
        vm.prank(whale);
        ISwapRouterLike(ROUTER).buy{value: 50 ether}(key, 0);
        (int24 twapAfter,) = HOOK.getTwapTick(300);
        emit log_named_int("TWAP tick before the pump", twapBefore);
        emit log_named_int("TWAP tick after the pump (same block)", twapAfter);

        address user = makeAddr("user");
        vm.deal(user, 2 ether);
        uint256 debtBefore = HOOK.totalDebtETH();
        vm.prank(user);
        vm.expectRevert(bytes4(keccak256("UnhealthyOpen()")));
        HOOK.openLong{value: 2 ether}(5, 1, block.timestamp);
        assertEq(HOOK.totalDebtETH(), debtBefore, "no debt taken at the pumped price");
    }

    /// The patch keeps leveraged longs working at an honest price: open, wait out the
    /// close cooldown, close, and claim the surplus.
    function test_patched_honestOpenAndClose() public {
        _applyPatch();
        (int24 twapTick, bool twapOk) = HOOK.getTwapTick(300);
        assertTrue(twapOk, "TWAP is warm at the fork block");
        emit log_named_int("TWAP tick", twapTick);

        address user = makeAddr("user");
        vm.deal(user, 1 ether);
        uint256 debtBefore = HOOK.totalDebtETH();

        vm.prank(user);
        (uint256 id, uint256 holding) = HOOK.openLong{value: 1 ether}(5, 1, block.timestamp);
        IBoostHookLike.Position memory p = HOOK.positions(id);
        assertEq(p.owner, user);
        assertEq(p.holdingTOKEN, holding);
        assertGt(holding, 0);
        assertApproxEqAbs(p.debtETH, 4 ether, 1 gwei, "borrowed 4x collateral");
        assertEq(HOOK.totalDebtETH(), debtBefore + p.debtETH, "debt recorded");
        emit log_named_decimal_uint("honest open: debtETH", p.debtETH, 18);
        emit log_named_decimal_uint("honest open: holdingTOKEN", holding, 18);

        vm.roll(block.number + 2);
        vm.warp(block.timestamp + 24);
        vm.prank(user);
        (uint256 returnedETH, uint256 sold) = HOOK.close(id, 10_000, 0, block.timestamp);
        assertEq(sold, holding, "whole holding sold");
        assertEq(HOOK.totalDebtETH(), debtBefore, "debt repaid on close");
        emit log_named_decimal_uint("honest close: returned ETH", returnedETH, 18);
        assertGt(returnedETH, 0.9 ether, "user gets most of the collateral back");
        vm.prank(user);
        HOOK.claim();
        assertEq(user.balance, returnedETH, "claimed");
    }
}

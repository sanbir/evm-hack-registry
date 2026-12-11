// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {AllbridgeDrain} from "./Allbridge_exp2.sol";

// Patch verification for the Allbridge Core BUSD Pool drain (BSC, April 2023).
//
// The fix (patch/fix.diff): the BUSD Pool gets the balance-ratio guard of the relaunched
// Allbridge Core Pool (validateBalanceRatio, 500 BP minimum) on withdraw(), swapToVUsd()
// and swapFromVUsd(). After each of these calls the smaller of tokenBalance and
// vUsdBalance must still be at least 5% of the larger one.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source (patch/src/Pool.sol)
// compiled with the on-chain contract's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs
// in "Patched" mode.
//
// The attack is AllbridgeDrain from test/Allbridge_exp2.sol (the DeFiHackLabs inline attack
// moved into its own contract), so it runs unchanged against both versions.
//
// Run offline: _shared/run_poc.sh 2023-04-Allbridge_exp2 --match-path test/Allbridge_exp2_patch.sol -vv

interface IERC20Like {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IPool {
    function tokenBalance() external view returns (uint256);
    function vUsdBalance() external view returns (uint256);
    function totalLpAmount() external view returns (uint256);
    function userInfo(address) external view returns (uint256 lpAmount, uint256 rewardDebt);
    function deposit(uint256 amount) external;
    function withdraw(uint256 amountLp) external;
}

interface IBridge {
    function swap(uint256 amount, bytes32 token, bytes32 receiveToken, address recipient) external;
}

contract AllbridgeExp2PatchTest is Test {
    IERC20Like constant BUSD = IERC20Like(0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56);
    IERC20Like constant USDT = IERC20Like(0x55d398326f99059fF775485246999027B3197955);
    IPool constant BUSD_POOL = IPool(0x179aaD597399B9ae078acFE2B746C09117799ca0);
    IPool constant USDT_POOL = IPool(0xB19Cd6AB3890f18B662904fd7a40C003703d2554);
    IBridge constant BRIDGE = IBridge(0x7E6c2522fEE4E74A0182B9C6159048361BC3260A);

    string constant PATCHED_RUNTIME = "patch/runtime/0x179aad597399b9ae078acfe2b746c09117799ca0.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 26_982_067);
        vm.label(address(BUSD), "BUSD");
        vm.label(address(USDT), "USDT");
        vm.label(address(BUSD_POOL), "BUSDPool");
        vm.label(address(USDT_POOL), "USDTPool");
        vm.label(address(BRIDGE), "Bridge");
    }

    /// The state already has code at this test contract's first CREATE address, so the
    /// attack contract is deployed with CREATE2 and a fixed salt.
    function _deployDrain() internal returns (AllbridgeDrain) {
        return new AllbridgeDrain{salt: bytes32(uint256(0xa11b))}();
    }

    function _applyPatch() internal {
        vm.etch(address(BUSD_POOL), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched pools are drained (same attack, same fork block).
    function test_vulnerable_exploitDrainsPools() public {
        uint256 busdPoolBefore = BUSD.balanceOf(address(BUSD_POOL));
        uint256 usdtPoolBefore = USDT.balanceOf(address(USDT_POOL));

        AllbridgeDrain drain = _deployDrain();
        drain.run();

        uint256 profit = BUSD.balanceOf(address(drain));
        emit log_named_decimal_uint("vulnerable: attacker BUSD profit", profit, 18);
        emit log_named_decimal_uint("vulnerable: BUSD pool lost", busdPoolBefore - BUSD.balanceOf(address(BUSD_POOL)), 18);
        emit log_named_decimal_uint("vulnerable: USDT pool lost", usdtPoolBefore - USDT.balanceOf(address(USDT_POOL)), 18);
        assertGt(profit, 500_000 ether, "vulnerable pools should be drained");
        assertLt(USDT.balanceOf(address(USDT_POOL)), usdtPoolBefore, "USDT pool loses liquidity");
    }

    /// The patched BUSD pool: the drain's withdraw() trips the balance-ratio guard and the
    /// whole flash-loan transaction reverts; neither pool loses anything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 busdPoolBefore = BUSD.balanceOf(address(BUSD_POOL));
        uint256 usdtPoolBefore = USDT.balanceOf(address(USDT_POOL));
        uint256 tokenBalanceBefore = BUSD_POOL.tokenBalance();
        uint256 vUsdBalanceBefore = BUSD_POOL.vUsdBalance();

        AllbridgeDrain drain = _deployDrain();
        vm.expectRevert(bytes("Pool: low token balance"));
        drain.run();

        emit log_named_decimal_uint("patched: attacker BUSD", BUSD.balanceOf(address(drain)), 18);
        emit log_named_decimal_uint("patched: BUSD pool balance", BUSD.balanceOf(address(BUSD_POOL)), 18);
        emit log_named_decimal_uint("patched: USDT pool balance", USDT.balanceOf(address(USDT_POOL)), 18);
        assertEq(BUSD.balanceOf(address(drain)), 0, "attacker keeps nothing");
        assertEq(BUSD.balanceOf(address(BUSD_POOL)), busdPoolBefore, "BUSD pool keeps its BUSD");
        assertEq(USDT.balanceOf(address(USDT_POOL)), usdtPoolBefore, "USDT pool keeps its USDT");
        assertEq(BUSD_POOL.tokenBalance(), tokenBalanceBefore, "tokenBalance unchanged");
        assertEq(BUSD_POOL.vUsdBalance(), vUsdBalanceBefore, "vUsdBalance unchanged");
    }

    /// The patched pool still serves honest users: deposit, a normal bridge swap into the
    /// pool (guard passes) and a full withdraw all work and return the deposit.
    function test_patched_depositSwapWithdrawStillWork() public {
        _applyPatch();
        address lp = makeAddr("lp");
        address trader = makeAddr("trader");
        deal(address(BUSD), lp, 100_000 ether);
        deal(address(USDT), trader, 10_000 ether);

        // LP deposits 100,000 BUSD into the balanced pool.
        vm.startPrank(lp);
        BUSD.approve(address(BUSD_POOL), type(uint256).max);
        BUSD_POOL.deposit(100_000 ether);
        vm.stopPrank();
        (uint256 lpAmount,) = BUSD_POOL.userInfo(lp);
        assertGt(lpAmount, 0, "LP minted");

        // A trader bridge-swaps 10,000 USDT into BUSD: swapToVUsd on the USDT pool and
        // swapFromVUsd on the patched BUSD pool both pass the ratio guard.
        vm.startPrank(trader);
        USDT.approve(address(USDT_POOL), type(uint256).max);
        BRIDGE.swap(
            10_000 ether,
            bytes32(uint256(uint160(address(USDT)))),
            bytes32(uint256(uint160(address(BUSD)))),
            trader
        );
        vm.stopPrank();
        uint256 received = BUSD.balanceOf(trader);
        emit log_named_decimal_uint("patched: trader received BUSD", received, 18);
        assertGt(received, 9_900 ether, "swap pays out about 1:1");

        // The LP withdraws its whole position and gets its deposit back (minus rounding).
        vm.prank(lp);
        BUSD_POOL.withdraw(lpAmount);
        uint256 back = BUSD.balanceOf(lp);
        emit log_named_decimal_uint("patched: LP withdrew BUSD", back, 18);
        assertGt(back, 99_500 ether, "LP gets its deposit back");
        assertLe(back, 100_100 ether, "LP is not overpaid");
    }
}

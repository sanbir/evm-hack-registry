// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import "./../interface.sol";
import {Exploit} from "./Allbridge_exp.sol";

// Patch verification for the Allbridge Core exploit (BSC, April 2023).
//
// The fix (patch/fix.diff): the BUSD Pool gets the balance-ratio guard of the relaunched
// Allbridge Core Pool (validateBalanceRatio, 500 BP minimum) on withdraw(), swapToVUsd() and
// swapFromVUsd(). After each of these calls the smaller of tokenBalance and vUsdBalance must
// still be at least 5% of the larger one. The patched runtime in patch/runtime/<address>.hex
// is the patched source (patch/src/Pool.sol) compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the
// same code the EVM Playground runs in "Patched" mode. It is etched over the BUSD pool, the
// pool whose withdrawal the attack uses to make it lopsided.
//
// Run offline: _shared/run_poc.sh 2023-04-Allbridge_exp --match-path test/Allbridge_patch.sol -vv

interface IAllbridgePool {
    function tokenBalance() external view returns (uint256);
    function vUsdBalance() external view returns (uint256);
    function totalLpAmount() external view returns (uint256);
    function userInfo(address user) external view returns (uint256 lpAmount, uint256 rewardDebt);
    function deposit(uint256 amount) external;
    function withdraw(uint256 amountLp) external;
}

interface IAllbridgeRouter {
    function swap(uint256 amount, bytes32 token, bytes32 receiveToken, address recipient) external;
}

contract AllbridgePatchTest is Test {
    IERC20 constant BUSD = IERC20(0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56);
    IERC20 constant BSC_USD = IERC20(0x55d398326f99059fF775485246999027B3197955);
    IAllbridgePool constant BUSD_POOL = IAllbridgePool(0x179aaD597399B9ae078acFE2B746C09117799ca0);
    IAllbridgePool constant BSCUSD_POOL = IAllbridgePool(0xB19Cd6AB3890f18B662904fd7a40C003703d2554);
    IAllbridgeRouter constant BRIDGE = IAllbridgeRouter(0x7E6c2522fEE4E74A0182B9C6159048361BC3260A);
    bytes32 constant BUSD_ID = bytes32(uint256(uint160(0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56)));
    bytes32 constant BSC_USD_ID = bytes32(uint256(uint160(0x55d398326f99059fF775485246999027B3197955)));

    string constant PATCHED_RUNTIME = "patch/runtime/0x179aad597399b9ae078acfe2b746c09117799ca0.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 26_982_067);
        vm.label(address(BUSD_POOL), "Allbridge BUSD pool");
        vm.label(address(BSCUSD_POOL), "Allbridge BSC-USD pool");
    }

    function _applyPatch() internal {
        vm.etch(address(BUSD_POOL), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The unmodified DeFiHackLabs Exploit from test/Allbridge_exp.sol. The fork state already
    /// holds the historical exploit contract at the plain CREATE address (the original test
    /// fails with CreateCollision), so it is deployed with CREATE2.
    function _newExploit() internal returns (Exploit) {
        return new Exploit{salt: bytes32(uint256(1))}();
    }

    /// Control: on the original code the attack nets ~549,874 BUSD and empties both pools.
    function test_vulnerable_exploitDrainsBothPools() public {
        uint256 busdPoolBefore = BUSD.balanceOf(address(BUSD_POOL));
        uint256 usdtPoolBefore = BSC_USD.balanceOf(address(BSCUSD_POOL));
        uint256 attackerBefore = BUSD.balanceOf(tx.origin);

        _newExploit().run();

        uint256 profit = BUSD.balanceOf(tx.origin) - attackerBefore;
        emit log_named_decimal_uint("vulnerable: attacker profit (BUSD)", profit, 18);
        emit log_named_decimal_uint("vulnerable: BUSD pool BUSD before", busdPoolBefore, 18);
        emit log_named_decimal_uint("vulnerable: BUSD pool BUSD after ", BUSD.balanceOf(address(BUSD_POOL)), 18);
        emit log_named_decimal_uint("vulnerable: BSC-USD pool BSC-USD before", usdtPoolBefore, 18);
        emit log_named_decimal_uint("vulnerable: BSC-USD pool BSC-USD after ", BSC_USD.balanceOf(address(BSCUSD_POOL)), 18);
        assertEq(profit, 549_874_391_584_307_393_758_024, "historical profit");
        assertLt(BUSD.balanceOf(address(BUSD_POOL)), busdPoolBefore / 5, "BUSD pool drained");
    }

    /// Same attack against the patched pool: the attacker's withdraw() would leave the BUSD pool
    /// 43,740 real units against 968M virtual ones, so it reverts with "Pool: low token balance".
    /// The flash-loan transaction unwinds and nothing leaves either pool.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 busdPoolBefore = BUSD.balanceOf(address(BUSD_POOL));
        uint256 usdtPoolBefore = BSC_USD.balanceOf(address(BSCUSD_POOL));
        uint256 tokenBalBefore = BUSD_POOL.tokenBalance();
        uint256 vUsdBalBefore = BUSD_POOL.vUsdBalance();
        uint256 attackerBefore = BUSD.balanceOf(tx.origin);

        Exploit exploit = _newExploit();
        vm.expectRevert(bytes("Pool: low token balance"));
        exploit.run();

        emit log_named_decimal_uint("patched: attacker BUSD gain", BUSD.balanceOf(tx.origin) - attackerBefore, 18);
        emit log_named_decimal_uint("patched: BUSD pool BUSD", BUSD.balanceOf(address(BUSD_POOL)), 18);
        emit log_named_decimal_uint("patched: BSC-USD pool BSC-USD", BSC_USD.balanceOf(address(BSCUSD_POOL)), 18);
        assertEq(BUSD.balanceOf(tx.origin), attackerBefore, "attacker gains nothing");
        assertEq(BUSD.balanceOf(address(BUSD_POOL)), busdPoolBefore, "BUSD pool keeps its BUSD");
        assertEq(BSC_USD.balanceOf(address(BSCUSD_POOL)), usdtPoolBefore, "BSC-USD pool keeps its BSC-USD");
        assertEq(BUSD_POOL.tokenBalance(), tokenBalBefore, "tokenBalance unchanged");
        assertEq(BUSD_POOL.vUsdBalance(), vUsdBalBefore, "vUsdBalance unchanged");
    }

    /// The step the fix changes, in isolation: after the attacker's deposit and imbalancing bridge
    /// swap (allowed: the pool stays well inside 20:1), the 4,830,262,616 LP withdrawal reverts,
    /// while a smaller withdrawal that keeps the pool inside the limit still pays out.
    function test_patched_lopsidedWithdrawRevertsSmallWithdrawWorks() public {
        _applyPatch();
        address lp = makeAddr("lp");
        deal(address(BUSD), lp, 5_000_000e18);
        deal(address(BSC_USD), lp, 495_784e18);
        vm.startPrank(lp);
        BUSD.approve(address(BUSD_POOL), type(uint256).max);
        BSC_USD.approve(address(BSCUSD_POOL), type(uint256).max);
        BUSD_POOL.deposit(5_000_000e18);
        BRIDGE.swap(495_784e18, BSC_USD_ID, BUSD_ID, lp); // pushes the BUSD pool vUSD-heavy
        emit log_named_uint("patched: BUSD pool tokenBalance after swap (SP)", BUSD_POOL.tokenBalance());
        emit log_named_uint("patched: BUSD pool vUsdBalance after swap (SP)", BUSD_POOL.vUsdBalance());

        vm.expectRevert(bytes("Pool: low token balance"));
        BUSD_POOL.withdraw(4_830_262_616);

        uint256 before = BUSD.balanceOf(lp);
        BUSD_POOL.withdraw(1_000_000_000);
        vm.stopPrank();
        uint256 received = BUSD.balanceOf(lp) - before;
        emit log_named_decimal_uint("patched: BUSD received for 1,000,000,000 LP", received, 18);
        assertGt(received, 900_000e18, "a withdrawal inside the limit still pays out");
        assertGe(
            BUSD_POOL.tokenBalance() * 10_000 / BUSD_POOL.vUsdBalance(), 500, "pool stays inside the 5% ratio"
        );
    }

    /// Honest use still works on the patched pool: an LP deposits and withdraws, the LP is burned,
    /// the pool stays solvent, and bridge swaps through the pool in both directions still work.
    function test_patched_depositWithdrawAndSwapStillWork() public {
        _applyPatch();
        address alice = makeAddr("alice");
        deal(address(BUSD), alice, 10_000e18);
        vm.startPrank(alice);
        BUSD.approve(address(BUSD_POOL), type(uint256).max);
        BSC_USD.approve(address(BSCUSD_POOL), type(uint256).max);
        BUSD_POOL.deposit(1_000e18);
        (uint256 lpAmount,) = BUSD_POOL.userInfo(alice);
        assertGt(lpAmount, 0, "LP minted");

        uint256 before = BUSD.balanceOf(alice);
        BUSD_POOL.withdraw(lpAmount);
        uint256 received = BUSD.balanceOf(alice) - before;
        emit log_named_decimal_uint("patched: honest LP deposits 1,000 BUSD, withdraws", received, 18);
        assertGt(received, 990e18, "LP gets its deposit back");
        (uint256 lpLeft,) = BUSD_POOL.userInfo(alice);
        assertEq(lpLeft, 0, "LP burned");
        assertGe(BUSD.balanceOf(address(BUSD_POOL)), BUSD_POOL.tokenBalance() * 1e15, "pool stays solvent");

        // Bridge swaps through the patched pool: BUSD -> BSC-USD (swapToVUsd) and back (swapFromVUsd).
        uint256 usdtBefore = BSC_USD.balanceOf(alice);
        BRIDGE.swap(1_000e18, BUSD_ID, BSC_USD_ID, alice);
        uint256 usdtOut = BSC_USD.balanceOf(alice) - usdtBefore;
        emit log_named_decimal_uint("patched: bridge swap 1,000 BUSD -> BSC-USD", usdtOut, 18);
        assertGt(usdtOut, 990e18, "swap still pays ~1:1");

        uint256 busdBefore = BUSD.balanceOf(alice);
        BRIDGE.swap(usdtOut, BSC_USD_ID, BUSD_ID, alice);
        vm.stopPrank();
        uint256 busdOut = BUSD.balanceOf(alice) - busdBefore;
        emit log_named_decimal_uint("patched: bridge swap back BSC-USD -> BUSD", busdOut, 18);
        assertGt(busdOut, 980e18, "reverse swap still pays ~1:1");
    }
}

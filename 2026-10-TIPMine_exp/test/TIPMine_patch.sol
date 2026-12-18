// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {TIPMinePlay} from "./TIPMinePlay.sol";

// Patch verification for TIPMine (BSC, Oct 2026).
//
// The fix (patch/fix.diff): mine() caps the day's release at 2% of the TIP the
// TIP/SOL pair holds right now (TIP.poolBalance()), on top of the existing 2% of the
// unmined supply. The release is burned / distributed out of the pair and the pair is
// synced, so this bounds how far one mine() call can move the pair's TIP reserve:
// the attacker can no longer shrink the pool with a buy first and let a fixed
// 2,000,000,000 TIP release wipe out what is left.
//
// The patched runtime in patch/runtime/<address>.hex is the patched source
// (patch/src/TIP/1015/TIPMine.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2026-10-TIPMine_exp --match-path test/TIPMine_patch.sol -vv

interface IERC20P {
    function balanceOf(address) external view returns (uint256);
}

interface IPairP {
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 ts);
}

interface ITIPMineP {
    function mine() external;
    function lastMineTime() external view returns (uint256);
    function totalMined() external view returns (uint256);
    function totalBurned() external view returns (uint256);
}

contract TIPMinePatchTest is Test {
    address constant SOL = 0x570A5D26f7765Ecb712C0924E4De545B89fD43dF;
    address constant TIP = 0x36D75b5A8c724B692FBA78aC2dd8cE933c0e1F4E;
    address constant PAIR = 0xb1E0FB4129314F3AEDAeD1a4061B22c20b3F1219;
    address constant MINE = 0x412c7bd213D4feA88b582A8A0E5B80e2F2d10993;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;

    uint256 constant WORKING_SOL = 36_000 ether; // the PoC's deal'd working capital
    string constant PATCHED_RUNTIME = "patch/runtime/0x412c7bd213d4fea88b582a8a0e5b80e2f2d10993.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 128_188_933);
        vm.label(MINE, "TIPMine");
        vm.label(TIP, "TIP");
        vm.label(SOL, "SOL");
        vm.label(PAIR, "TIP/SOL pair");
    }

    function _applyPatch() internal {
        vm.etch(MINE, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _reserves() internal view returns (uint256 tip, uint256 sol) {
        (uint112 r0, uint112 r1,) = IPairP(PAIR).getReserves();
        return (uint256(r0), uint256(r1));
    }

    /// The Playground's exploit (test/TIPMinePlay.sol): buy 1 SOL, dump 35,121 SOL, mine(), sell.
    function _attack() internal returns (TIPMinePlay attacker) {
        attacker = new TIPMinePlay();
        deal(SOL, address(attacker), WORKING_SOL);
        attacker.attack();
    }

    /// Control: on the original code the same attack drains the pair's SOL.
    function test_vulnerable_exploitDrainsPair() public {
        (, uint256 solBefore) = _reserves();
        TIPMinePlay attacker = _attack();
        uint256 finalSol = IERC20P(SOL).balanceOf(address(attacker));
        (uint256 tipAfter, uint256 solAfter) = _reserves();
        emit log_named_decimal_uint("vulnerable: pair SOL before", solBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair SOL after ", solAfter, 18);
        emit log_named_decimal_uint("vulnerable: pair TIP after ", tipAfter, 18);
        emit log_named_decimal_uint("vulnerable: attacker profit SOL", finalSol - WORKING_SOL, 18);
        assertGt(finalSol, WORKING_SOL + 600 ether, "vulnerable TIPMine should let the attacker drain the pair");
        assertLt(solAfter, 10 ether, "pair SOL drained");
    }

    /// The patched contract: same attack, mine() releases only 2% of the shrunken pool and the attack loses money.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        (, uint256 solBefore) = _reserves();
        uint256 deadBefore = IERC20P(TIP).balanceOf(DEAD);
        uint256 burnedBefore = ITIPMineP(MINE).totalBurned();

        TIPMinePlay attacker = _attack();

        uint256 finalSol = IERC20P(SOL).balanceOf(address(attacker));
        (uint256 tipAfter, uint256 solAfter) = _reserves();
        uint256 mineBurn = ITIPMineP(MINE).totalBurned() - burnedBefore;
        emit log_named_decimal_uint("patched: TIP released by mine()", ITIPMineP(MINE).totalMined(), 18);
        emit log_named_decimal_uint("patched: TIP burned by mine()  ", mineBurn, 18);
        emit log_named_decimal_uint("patched: attacker SOL end      ", finalSol, 18);
        emit log_named_decimal_uint("patched: attacker loss SOL     ", WORKING_SOL - finalSol, 18);
        emit log_named_decimal_uint("patched: pair SOL before       ", solBefore, 18);
        emit log_named_decimal_uint("patched: pair SOL after        ", solAfter, 18);
        emit log_named_decimal_uint("patched: pair TIP after        ", tipAfter, 18);

        assertLt(finalSol, WORKING_SOL, "attacker must not profit");
        assertGe(solAfter, solBefore, "the pair's SOL must not be drained");
        // mine() still ran (the timer was open) but released at most 2% of the pool,
        // ~40,001,076 TIP instead of 2,000,000,000.
        assertLt(ITIPMineP(MINE).totalMined(), 40_001_077 ether, "release capped at 2% of the pool");
        assertGt(ITIPMineP(MINE).totalMined(), 0, "mine() still released");
        assertGe(IERC20P(TIP).balanceOf(DEAD) - deadBefore, mineBurn, "the capped burn went to 0xdead");
    }

    /// The patch keeps the daily mine working: on an undisturbed pool it releases exactly what the original does.
    function test_patched_honestMineReleasesTwoPercent() public {
        // Original behaviour, for comparison.
        uint256 snap = vm.snapshotState();
        (uint256 tipBefore,) = _reserves();
        vm.prank(makeAddr("keeper"));
        ITIPMineP(MINE).mine();
        uint256 origMined = ITIPMineP(MINE).totalMined();
        uint256 origBurned = ITIPMineP(MINE).totalBurned();
        (uint256 origTipAfter,) = _reserves();
        vm.revertToState(snap);

        _applyPatch();
        vm.prank(makeAddr("keeper"));
        ITIPMineP(MINE).mine();
        (uint256 tipAfter,) = _reserves();
        emit log_named_decimal_uint("patched honest: pair TIP before", tipBefore, 18);
        emit log_named_decimal_uint("patched honest: TIP released   ", ITIPMineP(MINE).totalMined(), 18);
        emit log_named_decimal_uint("patched honest: TIP burned     ", ITIPMineP(MINE).totalBurned(), 18);
        emit log_named_decimal_uint("patched honest: pair TIP after ", tipAfter, 18);

        assertEq(ITIPMineP(MINE).totalMined(), tipBefore * 200 / 10000, "2% of the pool released");
        assertEq(ITIPMineP(MINE).totalMined(), origMined, "same release as the original");
        assertEq(ITIPMineP(MINE).totalBurned(), origBurned, "same burn as the original");
        assertEq(tipAfter, origTipAfter, "same pair reserve as the original");
        assertEq(ITIPMineP(MINE).lastMineTime(), block.timestamp, "timer advanced");

        vm.expectRevert(bytes("too early"));
        ITIPMineP(MINE).mine();
    }
}

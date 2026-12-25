// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-PREDICT.sol";

// Patch verification for the PREDICT trojaned-balanceOf drain (BNB Chain, 2026-12-10).
//
// The fix (patch/fix.diff): PREDICT's balanceOf view returns the real stored balance
// `_balances[account]` unconditionally, like the standard OpenZeppelin ERC20, instead of
// returning 0 whenever the real balance is below 800,000 PREDICT. PREDICT is the contract whose
// code is etched. patch/runtime/<address>.hex is the patched source compiled with the on-chain
// token's exact settings (the original source reproduces the deployed bytecode, so the patched
// runtime differs only by the fix); crypto-training's scripts/build-poc-patch.mjs builds it, and
// it is the same code the EVM Playground runs in "Patched" mode. vm.etch replaces only the code,
// so PREDICT's storage (its _balances, including the pool's reserve) is preserved.
//
// Run offline: bash ../_shared/run-poc/run_poc.sh 2026-12-PREDICT_exp --match-path test/PREDICT_patch.sol -vv

interface IToken {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
address constant PREDICT = 0xfAb8d3b7830ACEEC3475cdaB5d5Fd7A482d52C57;
address constant POOL_MANAGER = 0x28e2Ea090877bF75740558f6BFB36A5ffeE9e9dF;

contract PREDICT_patch is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xfab8d3b7830aceec3475cdab5d5fd7a482d52c57.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 138_432_318);
        vm.label(PREDICT, "PREDICT");
        vm.label(POOL_MANAGER, "Uniswap V4 PoolManager");
        vm.label(ATTACKER, "Attacker");
    }

    function _applyPatch() internal {
        vm.etch(PREDICT, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-PREDICT.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original PREDICT the Playground exploit drains the pool's BNB.
    function test_vulnerable_exploitDrainsPool() public {
        uint256 mgrPredictBefore = IToken(PREDICT).balanceOf(POOL_MANAGER);
        uint256 attackerBnbBefore = ATTACKER.balance;

        Exploit exploit = new Exploit();
        exploit.run();

        uint256 gain = ATTACKER.balance - attackerBnbBefore;
        emit log_named_decimal_uint("vulnerable: attacker BNB gain", gain, 18);
        assertApproxEqAbs(gain, 14.599_298_967_413_452_269 ether, 0.01 ether, "vulnerable pool should be drained");
        // Borrow-and-return leaves the manager's real PREDICT balance exactly as it was.
        assertEq(IToken(PREDICT).balanceOf(POOL_MANAGER), mgrPredictBefore, "manager PREDICT unchanged");
    }

    /// Patched PREDICT: the same exploit reverts and the pool keeps its BNB.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 mgrPredictBefore = IToken(PREDICT).balanceOf(POOL_MANAGER);
        uint256 mgrBnbBefore = POOL_MANAGER.balance;
        uint256 attackerBnbBefore = ATTACKER.balance;

        Exploit exploit = new Exploit();
        // With an honest balanceOf the sync snapshot is truthful, so the phantom credit covers
        // nothing and v4 reverts the unlock with CurrencyNotSettled.
        vm.expectRevert();
        exploit.run();

        emit log_named_decimal_uint("patched: attacker BNB gain", ATTACKER.balance - attackerBnbBefore, 18);
        assertEq(ATTACKER.balance, attackerBnbBefore, "attacker gains nothing");
        assertEq(POOL_MANAGER.balance, mgrBnbBefore, "pool keeps its BNB");
        assertEq(IToken(PREDICT).balanceOf(POOL_MANAGER), mgrPredictBefore, "pool PREDICT untouched");
    }

    /// The patched token is honest: balanceOf below 800,000 now returns the real balance, not 0,
    /// and ordinary transfers still move real balances (the fix only changes the view).
    function test_patched_balanceOfHonest() public {
        _applyPatch();
        // The PoolManager's reserve is above the old cliff, so it reads the same either way.
        uint256 mgr = IToken(PREDICT).balanceOf(POOL_MANAGER);
        assertGt(mgr, 800_000 ether, "reserve above the old cliff");

        // A fresh holder given a small (sub-cliff) balance reads it truthfully now (the vulnerable
        // view would have returned 0). Move 1,000 PREDICT from the pool manager with its own prank.
        address holder = address(0xBEEF);
        vm.prank(POOL_MANAGER);
        IToken(PREDICT).transfer(holder, 1_000 ether);
        assertEq(IToken(PREDICT).balanceOf(holder), 1_000 ether, "sub-cliff balance read truthfully");
        assertEq(IToken(PREDICT).balanceOf(POOL_MANAGER), mgr - 1_000 ether, "real balances still move");
    }
}

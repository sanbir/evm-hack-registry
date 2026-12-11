// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): in Pool._calculateSupply the token
// loop now ends right after the `_r` update, so delta and the convergence check run once per
// Newton iteration, after every token, as in yETH `_calc_supply` and the review's diff.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/36349-h-09-wrong-loop-area-pashov-audit-group-none-lucidly-markdow.sol";

// Patch verification for finding 36349 (Lucidly H-09, "Wrong loop area"). The control (the attack
// succeeds on the original code) is the PoC's own test,
// test/36349-h-09-wrong-loop-area-pashov-audit-group-none-lucidly-markdow_exp.sol.
//
// Run offline: forge test --offline -vv

/// Test-only harness: exposes the patched Pool's internal supply calculation.
contract PoolHarness is Pool {
    constructor(Asset token_, LpToken lp_) Pool(token_, lp_) {}

    function calculateSupply(
        uint256 numTokens_,
        uint256 supply_,
        uint256 amplification_,
        uint256 virtualBalanceProd_,
        uint256 virtualBalanceSum_
    ) external returns (uint256, uint256) {
        return _calculateSupply(numTokens_, supply_, amplification_, virtualBalanceProd_, virtualBalanceSum_);
    }
}

contract WrongLoopAreaPatchTest is Test {
    uint256 internal constant RESERVE = 1000 ether;
    uint256 internal constant SUPPLY = 900 ether;

    /// Same attack, patched Pool: the first Newton step now checks delta 200 (not 0), so the
    /// function does not return 1100. The next step underflows and the whole run() is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        Pool pool = exp.pool();
        Asset token = exp.token();
        LpToken lp = exp.lp();

        vm.expectRevert(stdError.arithmeticError);
        exp.run();

        // Nothing was minted or paid; run() (seed included) is rolled back.
        assertEq(token.balanceOf(address(exp)), 0, "attacker got no token0");
        assertEq(lp.balanceOf(address(exp)), 0, "attacker got no LP");
        assertEq(pool.paid(), 0, "nothing paid");
        assertEq(pool.minted(), 0, "nothing minted");

        // The same two calls step by step: after seeding, the zero-deposit sync cannot pay out.
        pool.seed();
        vm.expectRevert(stdError.arithmeticError);
        pool.syncAndWithdraw(address(this));

        assertEq(pool.supply(), SUPPLY, "supply stays 900");
        assertEq(pool.reserve(), RESERVE, "reserve stays 1000");
        assertEq(token.balanceOf(address(pool)), RESERVE, "pool keeps 1000 token0");
        assertEq(token.balanceOf(address(this)), 0, "caller got no token0");
        assertEq(lp.totalSupply(), SUPPLY, "no LP minted");
        assertEq(lp.balanceOf(address(this)), 0, "caller got no LP");
    }

    /// The patched calculation still returns the supply of a balanced pool: with supply 1000,
    /// sum 1000, product 1 and amplification 2, sp equals s after both tokens are updated, so
    /// delta is 0 and the function returns the unchanged supply in the first Newton step.
    function test_patched_balancedPoolSupplyUnchanged() public {
        PoolHarness pool = new PoolHarness(new Asset(), new LpToken());

        (uint256 nextSupply,) = pool.calculateSupply(2, 1000 ether, 2 ether, 1 ether, 1000 ether);
        assertEq(nextSupply, 1000 ether, "balanced pool: supply unchanged");
        assertEq(pool.lastDelta(), 0, "no non-converged step was recorded");

        // A single-token pool behaves as before (its token loop has one pass either way).
        (nextSupply,) = pool.calculateSupply(1, 1000 ether, 2 ether, 1 ether, 1000 ether);
        assertEq(nextSupply, 1000 ether, "single token: supply unchanged");
    }
}

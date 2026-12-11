// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vulnerable.getLoanLiquidity
// returns the deposit counted once (`deposit`) instead of the inflated `deposit * 1000`.
// In the real Folks Finance code the inflation comes from zero-fAmount deposits pushing the
// same pool into `loan.colPools` again and again, so getLoanLiquidity sums one balance many
// times. Folks' fix (PR #204) makes UserLoanLogic.increaseCollateral ignore a zero fAmount,
// so colPools never holds duplicates. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and its attack.
import "../patch/src/test/61051-folks-unlimited-loan-health.sol";

// Patch verification for finding 61051 (Folks Finance, Immunefi Boost 33816: unlimited loan
// for a minimum deposit through the collateral over-count in getLoanLiquidity).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61051-folks-unlimited-loan-health_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61051PatchTest is Test {
    /// Same attack, patched contract: the 1-unit deposit is worth 1, not 1000, so it no longer
    /// covers the 100-unit loan and the exploit's health check fails.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Vulnerable v = e.bug();
        assertEq(v.deposit(), 1, "setup: minimal deposit");
        assertEq(v.debt(), 100, "setup: outsized loan");

        e.attack();

        assertEq(v.getLoanLiquidity(), 1, "collateral counted once");
        assertFalse(e.success(), "a 1-unit deposit no longer backs a 100-unit loan");
        console2.log("patched: loan liquidity for a 1-unit deposit =", v.getLoanLiquidity());
    }

    /// The patched getLoanLiquidity still serves honest borrowers: a loan backed by enough real
    /// collateral is healthy, and the liquidity always equals the collateral actually deposited.
    function test_patched_realCollateralStillBacksLoan() public {
        Vulnerable v = new Vulnerable();
        // deposit is slot 0, debt is slot 1 (two full uint256 slots, no packing)
        vm.store(address(v), bytes32(uint256(0)), bytes32(uint256(250)));
        assertEq(v.deposit(), 250, "deposit raised");
        assertEq(v.getLoanLiquidity(), 250, "liquidity equals the deposit");
        assertGt(v.getLoanLiquidity(), v.debt(), "250 of collateral backs the 100 loan");

        vm.store(address(v), bytes32(uint256(0)), bytes32(uint256(100)));
        assertEq(v.getLoanLiquidity(), v.debt(), "exactly collateralized at 100");

        vm.store(address(v), bytes32(uint256(0)), bytes32(uint256(99)));
        assertLt(v.getLoanLiquidity(), v.debt(), "99 of collateral does not back a 100 loan");

        vm.store(address(v), bytes32(uint256(0)), bytes32(uint256(1e30)));
        assertEq(v.getLoanLiquidity(), 1e30, "large deposits are not scaled");
    }
}

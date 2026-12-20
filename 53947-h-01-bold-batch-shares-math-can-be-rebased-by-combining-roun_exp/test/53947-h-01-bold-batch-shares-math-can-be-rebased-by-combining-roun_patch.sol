// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): BatchShares.increaseDebt
// rounds the new debt shares up, so a 99 increase against 1 share and 100 debt mints
// 1 share instead of 0. Everything else is byte-for-byte the vulnerable file,
// including BatchSharesFixed, the Exploit and the attack it runs.
import "../patch/src/test/53947-h-01-bold-batch-shares-math-can-be-rebased-by-combining-roun.sol";

// Patch verification for finding 53947 (batch share mint truncates to zero).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53947-h-01-bold-batch-shares-math-can-be-rebased-by-combining-roun_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53947PatchTest is Test {
    /// Same attack, patched BatchShares: the 99 increase mints 1 share, so the
    /// exploit's check that it received 0 shares fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        BatchShares batch = e.batch();
        Bold bold = e.bold();

        vm.expectRevert(bytes("shares"));
        e.run();

        // Constructor state is intact: the existing share still represents 100 debt.
        assertEq(batch.totalDebtShares(), 1, "supply unchanged");
        assertEq(batch.batchDebt(), 100, "batch debt unchanged");
        assertEq(batch.recordedDebt(address(0xBEEF)), 100, "existing share not rebased");
        assertEq(batch.sharesOf(address(e)), 0, "attacker holds no shares");
        assertEq(bold.balanceOf(address(e)), 0, "exploit holds no BOLD");
        assertEq(bold.balanceOf(address(this)), 0, "attacker received nothing");

        // The same 99 increase, outside the reverting run: 1 share is minted and owed.
        uint256 sharesDelta = batch.increaseDebt(99);
        assertEq(sharesDelta, 1, "99 rounds up to 1 share");
        assertEq(batch.totalDebtShares(), 2, "shares increased");
        assertEq(batch.recordedDebt(address(this)), 99, "caller owes the 99");
        assertEq(batch.recordedDebt(address(0xBEEF)), 99, "existing share was not rebased upward");
        console2.log("patched sharesDelta for a 99 increase", sharesDelta);
        console2.log("patched caller recordedDebt", batch.recordedDebt(address(this)));
        console2.log("patched existing share recordedDebt", batch.recordedDebt(address(0xBEEF)));
    }

    /// The patched batch still serves an honest debt increase: an exact multiple of
    /// the current debt-per-share mints the matching shares, and recordedDebt follows.
    function test_patched_increaseDebtMintsFairShares() public {
        Bold bold = new Bold();
        BatchShares batch = new BatchShares(address(bold));

        assertEq(batch.recordedDebt(address(0xBEEF)), 100, "starting debt");
        uint256 sharesDelta = batch.increaseDebt(100);
        assertEq(sharesDelta, 1, "100 debt at 100 per share mints 1 share");
        assertEq(batch.sharesOf(address(this)), 1, "share credited");
        assertEq(batch.totalDebtShares(), 2, "supply 2");
        assertEq(batch.batchDebt(), 200, "batch debt 200");
        assertEq(bold.balanceOf(address(this)), 100, "100 BOLD minted");
        assertEq(batch.recordedDebt(address(this)), 100, "caller owes 100");
        assertEq(batch.recordedDebt(address(0xBEEF)), 100, "existing share still 100");
    }
}

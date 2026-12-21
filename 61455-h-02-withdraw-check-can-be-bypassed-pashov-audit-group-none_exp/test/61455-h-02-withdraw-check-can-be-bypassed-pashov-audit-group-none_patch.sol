// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultEscrow.withdraw()
// accumulates lastWithdraws for the current block and requires vaultEquity >=
// lastWithdraws, as Blueberry shipped in commit 8a0733b. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import {
    Exploit,
    VaultEscrow,
    VaultEquityPrecompile,
    L1Write,
    MockUSDC,
    Errors
} from "../patch/src/test/61455-h-02-withdraw-check-can-be-bypassed-pashov-audit-group-none.sol";

// Patch verification for finding 61455 (H-02): VaultEscrow.withdraw() trusted a
// once-per-block precompile equity, so two same-block withdrawals both passed.
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61455-h-02-withdraw-check-can-be-bypassed-pashov-audit-group-none_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61455PatchTest is Test {
    uint64 internal constant EQUITY = 1_000e6;
    uint64 internal constant HONEST = 1_000e6;
    address internal constant VAULT = address(uint160(0xA17F));

    /// Same attack, patched VaultEscrow: the second same-block withdrawal
    /// pushes lastWithdraws past the block-start equity and reverts, so the
    /// first payout is rolled back with it.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockUSDC usdc = e.usdc();
        L1Write l1 = e.l1();

        assertEq(usdc.balanceOf(address(e)), 0, "setup: attacker holds 0");
        assertEq(usdc.balanceOf(address(l1)), uint256(EQUITY) + uint256(HONEST), "setup: reserve 2000 USDC");

        vm.expectRevert(Errors.INSUFFICIENT_VAULT_EQUITY.selector);
        e.run();

        assertEq(usdc.balanceOf(address(e)), 0, "attacker got nothing");
        assertEq(usdc.balanceOf(address(l1)), uint256(EQUITY) + uint256(HONEST), "pooled reserve intact");
        assertEq(e.received(), 0, "run() did not complete");
        assertEq(e.stolen(), 0, "nothing stolen");
    }

    /// Honest wrapper flow: partial withdrawals that sum to the block-start
    /// equity still pay out; a further same-block request reverts; a later
    /// block can withdraw again after the equity is resynced.
    function test_patched_withdrawWithinEquityStillPays() public {
        MockUSDC usdc = new MockUSDC();
        VaultEquityPrecompile precompile = new VaultEquityPrecompile();
        L1Write l1 = new L1Write(usdc);
        VaultEscrow escrow = new VaultEscrow(
            address(precompile), l1, VAULT, 0, 6, 6, address(l1), address(this)
        );

        usdc.mint(address(l1), uint256(EQUITY) + uint256(HONEST));
        precompile.syncEquity(EQUITY);

        escrow.withdraw(400e6);
        assertEq(usdc.balanceOf(address(this)), 400e6, "first partial payout");
        escrow.withdraw(600e6);
        assertEq(usdc.balanceOf(address(this)), uint256(EQUITY), "second partial fills the equity");
        assertEq(usdc.balanceOf(address(l1)), uint256(HONEST), "honest depositor's 1000 USDC remains");

        vm.expectRevert(Errors.INSUFFICIENT_VAULT_EQUITY.selector);
        escrow.withdraw(1);

        vm.roll(block.number + 1);
        precompile.syncEquity(400e6);
        escrow.withdraw(400e6);
        assertEq(usdc.balanceOf(address(this)), uint256(EQUITY) + 400e6, "next block pays the resynced equity");
        assertEq(usdc.balanceOf(address(l1)), uint256(HONEST) - 400e6, "reserve reduced by the later payout");
    }
}

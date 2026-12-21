// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): PanopticVaultAccountant.computeNAV
// sets poolExposure1 to shortPremium.leftSlot() - longPremium.leftSlot(), the operand order
// Panoptic shipped in hypovault commit f034e6f7ea. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/62092-h-01-the-poolexposure-for-token1-is-erroneously-calculated-a.sol";

// Patch verification for finding 62092 (token1 poolExposure operands reversed).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/62092-h-01-the-poolexposure-for-token1-is-erroneously-calculated-a_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding62092PatchTest is Test {
    /// Same attack, patched accountant: computeNAV returns 1250e18, so the run's
    /// check that NAV was the understated 1050e18 reverts and nothing is extracted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        HypoVault vault = e.vault();
        MockERC20 underlying = e.underlying();

        vm.expectRevert(bytes("buggy nav"));
        e.run();

        // run() rolled back: the seed, deposit and redeem never committed.
        assertEq(underlying.balanceOf(address(vault)), 0, "vault cash unchanged");
        assertEq(vault.totalShares(), 0, "no shares minted");
        assertEq(underlying.balanceOf(address(e)), 0, "attacker holds nothing");
        assertEq(e.attackerProfit(), 0, "no profit booked");
        assertEq(e.buggyNav(), 0, "nav not stored");

        // The same premiums the exploit configures now price NAV at the fair 1250e18.
        MockPanopticPool pool = e.mockPool();
        PanopticVaultAccountant accountant = e.accountant();
        pool.setMockPremiums(
            LeftRight.wrap((uint256(150e18) << 128) | uint256(200e18)),
            LeftRight.wrap((uint256(50e18) << 128) | uint256(50e18))
        );
        underlying.setBalance(address(vault), 1000e18);
        uint256 nav = accountant.computeNAV(address(vault));
        assertEq(nav, 1250e18, "fair nav");
        assertEq(accountant.computeNAVCorrect(address(vault)), 1250e18, "matches correct helper");
        console2.log("patched computeNAV");
        console2.log(nav);
    }

    /// Honest deposit and redeem still work: NAV includes token1 short-minus-long,
    /// a depositor is minted fair shares, and redeem returns the assets paid in.
    function test_patched_depositRedeemAtFairNav() public {
        MockERC20 u = new MockERC20("U");
        MockPanopticPool p = new MockPanopticPool();
        PanopticVaultAccountant a = new PanopticVaultAccountant(p, u);
        HypoVault vault = new HypoVault(u, a);

        p.setMockPremiums(
            LeftRight.wrap((uint256(150e18) << 128) | uint256(200e18)),
            LeftRight.wrap((uint256(50e18) << 128) | uint256(50e18))
        );

        u.mint(address(this), 1000e18);
        u.approve(address(vault), type(uint256).max);
        vault.seed(1000e18, 1000e18);

        assertEq(a.computeNAV(address(vault)), 1250e18, "nav cash 1000 + net premium 250");
        assertEq(a.computeNAVCorrect(address(vault)), 1250e18, "helper agrees");

        u.mint(address(this), 1250e18);
        uint256 shares = vault.deposit(1250e18);
        assertEq(shares, 1000e18, "fair shares: 1250 * 1000 / 1250");
        assertEq(vault.totalShares(), 2000e18, "lp + depositor");

        uint256 before = u.balanceOf(address(this));
        uint256 out = vault.redeem(shares);
        assertEq(out, 1250e18, "redeem returns the deposit");
        assertEq(u.balanceOf(address(this)) - before, 1250e18, "tokens received");
        assertEq(vault.sharesOf(address(this)), 1000e18, "lp shares remain");
        console2.log("honest deposit shares");
        console2.log(shares);
        console2.log("honest redeem out");
        console2.log(out);
    }
}

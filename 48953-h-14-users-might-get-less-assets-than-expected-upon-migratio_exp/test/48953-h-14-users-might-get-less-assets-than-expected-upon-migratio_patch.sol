// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): after minting BathV2,
// V2Migrator.migrate() values the minted shares at the current exchange rate (a simulated
// redeem) and reverts with "migrate: SLIPPAGE" if the migration would lose more than 1% of
// the underlying it withdrew from BathV1. Everything else is byte-for-byte the vulnerable
// file, including the Exploit and the attack it runs.
import "../patch/src/test/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio.sol";

// Patch verification for finding 48953 (Rubicon H-14, no slippage bound on migration).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/48953-h-14-users-might-get-less-assets-than-expected-upon-migratio_exp.sol.
//
// Run offline: forge test --offline -vv
contract MigrationSlippagePatchTest is Test {
    /// Same attack, patched migrator: the victim's mint would be worth 0, so migrate()
    /// reverts and the whole run (inflation, migration, drain) is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MockERC20 underlying = exploit.underlying();
        BathV1 v1 = exploit.v1();
        BathV2 v2 = exploit.v2();
        address victim = address(exploit.victim());
        address attacker = address(exploit.attacker());

        vm.expectRevert(bytes("migrate: SLIPPAGE"));
        exploit.run();

        // The victim still holds its 100e18 BathV1 position, fully backed.
        assertEq(v1.balanceOf(victim), 100e18, "victim keeps V1 shares");
        assertEq(underlying.balanceOf(address(v1)), 100e18, "V1 still holds the underlying");
        // Nothing was stolen: the attacker has only its own seed + donation budget.
        assertEq(underlying.balanceOf(attacker), 1 + 100e18, "attacker gained nothing");
        assertEq(exploit.attackerProfit(), 0, "no profit recorded");
        assertEq(v2.totalSupply(), 0, "no V2 shares exist");
    }

    /// A smaller inflation that still mints the victim some shares is caught too: with a
    /// 20e18 donation the victim gets 4 of 5 shares, worth 96e18 of its 100e18 (a 4% loss).
    /// The bound is on value lost, not only on zero shares.
    function test_patched_partialInflationAlsoReverts() public {
        (MockERC20 u, BathV1 v1, BathV2 v2, V2Migrator m, Actor victim) = _deploy();
        Actor attacker = new Actor();
        u.mint(address(attacker), 1 + 20e18);
        attacker.seedAndInflate(v2, u, 1, 20e18); // rate ~ 20e18 underlying per share

        victim.approveV1(v1, address(m), type(uint256).max);
        vm.expectRevert(bytes("migrate: SLIPPAGE"));
        victim.doMigrate(m, v1);
        assertEq(v1.balanceOf(address(victim)), 100e18, "victim keeps V1 shares");
    }

    /// Honest migrations still work: into an empty V2 pool and into a pool that already
    /// has depositors and accrued value, the migrator receives V2 shares worth what it
    /// withdrew (within rounding) and can redeem them.
    function test_patched_honestMigrationStillWorks() public {
        (MockERC20 u, BathV1 v1, BathV2 v2, V2Migrator m, Actor victim) = _deploy();

        // Empty V2 pool: 1:1.
        victim.approveV1(v1, address(m), type(uint256).max);
        victim.doMigrate(m, v1);
        assertEq(v1.balanceOf(address(victim)), 0, "V1 position moved");
        assertEq(v2.balanceOf(address(victim)), 100e18, "100e18 V2 shares");
        victim.redeemAll(v2);
        assertEq(u.balanceOf(address(victim)), 100e18, "redeems back 100e18");

        // V2 pool with an existing depositor and 10% accrued value (rate 1.1).
        Actor lp = new Actor();
        u.mint(address(lp), 50e18 + 5e18);
        lp.seedAndInflate(v2, u, 50e18, 5e18);
        assertEq(v2.exchangeRateStored(), 1.1e18, "rate 1.1");

        Actor user2 = new Actor();
        u.mint(address(user2), 33e18);
        user2.depositV1(v1, u, 33e18);
        user2.approveV1(v1, address(m), type(uint256).max);
        user2.doMigrate(m, v1);
        assertEq(v2.balanceOf(address(user2)), 30e18, "33e18 / 1.1 = 30e18 shares");
        user2.redeemAll(v2);
        assertEq(u.balanceOf(address(user2)), 33e18, "redeems back 33e18");
    }

    function _deploy() internal returns (MockERC20 u, BathV1 v1, BathV2 v2, V2Migrator m, Actor victim) {
        u = new MockERC20("TEST", "TEST");
        v1 = new BathV1(u);
        v2 = new BathV2(u);
        m = new V2Migrator();
        m.setPool(address(v1), address(v2));
        victim = new Actor();
        u.mint(address(victim), 100e18);
        victim.depositV1(v1, u, 100e18);
    }
}

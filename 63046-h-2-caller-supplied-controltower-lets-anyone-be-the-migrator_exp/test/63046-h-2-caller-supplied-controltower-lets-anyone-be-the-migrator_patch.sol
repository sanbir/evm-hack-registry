// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Market.migrateFrom no longer
// takes a ControlTower argument and checks the market's own trusted `controlTower`, the fix
// Tangent shipped (commit 925e46f). The Exploit sends the same calldata as before (it reaches
// the old selector through IMarketV1, because the patched Market no longer has it).
import "../patch/src/test/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator.sol";

/// The protocol's real ControlTower, reduced to the migrator registry: only its admin can
/// register a position migrator.
contract CanonicalControlTower is IControlTower {
    address public immutable admin;
    mapping(address => bool) internal migrators;

    constructor() {
        admin = msg.sender;
    }

    function setPositionMigrator(address migrator, bool enabled) external {
        require(msg.sender == admin, "not admin");
        migrators[migrator] = enabled;
    }

    function isPositionMigrator(address account) external view returns (bool) {
        return migrators[account];
    }
}

// Patch verification for finding 63046 (caller-supplied ControlTower lets anyone be the migrator).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/63046-h-2-caller-supplied-controltower-lets-anyone-be-the-migrator_exp.sol.
//
// Run offline: forge test --offline -vv
contract CallerSuppliedControlTowerPatchTest is Test {
    address internal constant MIGRATOOR = address(0x4D16);
    address internal constant ATTACKER = address(0xBAD);

    /// Installs the canonical ControlTower at the address the patched Market trusts, with
    /// MIGRATOOR registered as the only position migrator.
    function _installControlTower(Market market) internal returns (CanonicalControlTower tower) {
        address canonical = address(market.controlTower());
        CanonicalControlTower impl = new CanonicalControlTower();
        vm.etch(canonical, address(impl).code); // admin (this test) is an immutable, so it is kept
        tower = CanonicalControlTower(canonical);
        tower.setPositionMigrator(MIGRATOOR, true);
    }

    /// Same attack, patched Market: the migrateFrom(fakeTower) call hits no function and
    /// reverts, so the attacker never gets migrator power and nothing is migrated.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        address market = vm.computeCreateAddress(address(exploit), 1);

        vm.expectRevert(bytes(""));
        exploit.run();

        assertFalse(exploit.harmed(), "attacker recorded no migration");
        assertEq(market.code.length, 0, "whole run rolled back, no migrated market left behind");
    }

    /// The bypass is gone even with a real ControlTower in place: the attacker's fake tower
    /// is no longer consulted, and the trusted one does not list the attacker.
    function test_patched_attackerCannotBeMigrator() public {
        Market market = new Market();
        _installControlTower(market);
        FakeControlTower fake = new FakeControlTower();

        vm.prank(ATTACKER);
        (bool ok,) = address(market).call(abi.encodeWithSignature("migrateFrom(address)", address(fake)));
        assertFalse(ok, "old caller-supplied-tower entry point is gone");

        vm.prank(ATTACKER);
        vm.expectRevert(bytes("not migrator"));
        market.migrateFrom();

        assertFalse(market.migrated(), "no migration by the attacker");
    }

    /// The migrator registered in the market's trusted ControlTower can still migrate.
    function test_patched_registeredMigratorCanMigrate() public {
        Market market = new Market();
        CanonicalControlTower tower = _installControlTower(market);
        assertTrue(tower.isPositionMigrator(MIGRATOOR), "setup: migratoor registered");

        vm.prank(MIGRATOOR);
        market.migrateFrom();
        assertTrue(market.migrated(), "registered migrator migrates");

        // Deregistering in the ControlTower takes effect immediately on the market.
        Market market2 = new Market();
        tower.setPositionMigrator(MIGRATOOR, false);
        vm.prank(MIGRATOOR);
        vm.expectRevert(bytes("not migrator"));
        market2.migrateFrom();
        assertFalse(market2.migrated(), "deregistered migrator rejected");
    }
}

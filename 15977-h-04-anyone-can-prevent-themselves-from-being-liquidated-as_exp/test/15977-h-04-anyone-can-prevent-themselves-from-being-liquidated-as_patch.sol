// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NFTFloorOracle.removeFeeder
// requires DEFAULT_ADMIN_ROLE (onlyRole replaces onlyWhenFeederExisted), the fix ParaSpace
// shipped in paraspace-core commit 780ff79. The admin is the named ADMIN constant instead of
// whoever deploys the oracle (ParaSpace grants it to initialize's _admin argument).
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its attack.
import "../patch/src/test/15977-h-04-anyone-can-prevent-themselves-from-being-liquidated-as.sol";

// Patch verification for finding 15977 (Code4rena 2022-11-paraspace H-04).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/15977-h-04-anyone-can-prevent-themselves-from-being-liquidated-as_exp.sol.
//
// Run offline: forge test --offline -vv
contract NFTFloorOraclePatchTest is Test {
    address constant NFT_ASSET = address(0xBEEF);
    address constant FEEDER = address(0xFEED);

    /// Same attack, patched oracle: the non-admin removeFeeder call reverts, the feeder keeps
    /// its UPDATER_ROLE and liquidations keep working.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        NFTFloorOracle oracle = exploit.oracle();
        LiquidationGate gate = exploit.gate();
        assertFalse(oracle.hasRole(oracle.DEFAULT_ADMIN_ROLE(), address(exploit)), "exploit is not an admin");

        vm.expectRevert(bytes("missing role"));
        exploit.run();

        // The keeper set is intact: the feeder is still registered and can still update prices.
        assertEq(oracle.feederCount(), 1, "feeder still registered");
        assertEq(oracle.feeders(0), FEEDER, "same feeder");
        assertTrue(oracle.hasRole(oracle.UPDATER_ROLE(), FEEDER), "UPDATER_ROLE kept");

        vm.roll(block.number + 1000);
        vm.prank(FEEDER);
        oracle.setPrice(NFT_ASSET, 90 ether);
        assertEq(oracle.getPrice(NFT_ASSET), 90 ether, "fresh price");

        // Liquidations still go through.
        assertTrue(gate.liquidateERC721(address(0xB0), 1), "liquidation works");
        assertTrue(gate.lastLiquidationOk(), "liquidation recorded");
    }

    /// The admin can still remove (and thereby rotate out) a feeder; nobody else can.
    function test_patched_adminCanRemoveFeeder() public {
        NFTFloorOracle oracle = new NFTFloorOracle(NFT_ASSET, FEEDER, 1800);
        address admin = oracle.ADMIN();
        assertTrue(oracle.hasRole(oracle.DEFAULT_ADMIN_ROLE(), admin), "ADMIN holds the admin role");
        assertFalse(oracle.hasRole(oracle.DEFAULT_ADMIN_ROLE(), address(this)), "deployer is not admin");

        // The deployer and the feeder itself are not admins.
        vm.expectRevert(bytes("missing role"));
        oracle.removeFeeder(FEEDER);
        vm.prank(FEEDER);
        vm.expectRevert(bytes("missing role"));
        oracle.removeFeeder(FEEDER);
        assertEq(oracle.feederCount(), 1, "feeder still there");

        // The admin removes the feeder: list emptied, UPDATER_ROLE revoked.
        vm.prank(admin);
        oracle.removeFeeder(FEEDER);
        assertEq(oracle.feederCount(), 0, "feeder removed");
        assertFalse(oracle.hasRole(oracle.UPDATER_ROLE(), FEEDER), "UPDATER_ROLE revoked");

        // Removing an unknown feeder still reverts on the existence check.
        vm.prank(admin);
        vm.expectRevert(bytes("feeder not exist"));
        oracle.removeFeeder(FEEDER);
    }
}

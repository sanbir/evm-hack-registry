// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): StoreV2 declares accessControl right
// after gns, where StoreV1 has it, and appends gnsStaking and linkErc677 after the mapping, so the
// upgrade no longer moves the mapping's storage slot. Everything else is byte-for-byte the
// vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/37790-h-01-lost-roles-after-the-proxy-upgrade-pashov-audit-group-n.sol";

// Patch verification for finding 37790 (Gains Network H-01, lost roles after the proxy upgrade).
// The control (the upgrade drops the role on the original code) is the PoC's own test,
// test/37790-h-01-lost-roles-after-the-proxy-upgrade-pashov-audit-group-n_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding37790PatchTest is Test {
    /// Same run, patched StoreV2: the role granted under StoreV1 is still found after the
    /// upgrade, so the exploit's check that it was lost fails and the run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        StoreV1 v1 = e.v1();
        StoreV2 v2 = e.v2();
        DiamondProxy proxy = e.proxy();
        Manager manager = e.manager();

        vm.expectRevert(bytes("role survived"));
        e.run();
        assertFalse(e.gatedBricked(), "no bricked gate recorded");

        // Replay the same upgrade on the exploit's own contracts: the role survives it and the
        // role-gated admin call still works.
        proxy.upgradeTo(address(v1));
        StoreV1(address(proxy)).grantRole(address(manager), ROLES_MANAGER);
        assertTrue(StoreV1(address(proxy)).hasRole(address(manager), ROLES_MANAGER), "role before upgrade");
        proxy.upgradeTo(address(v2));
        bool roleAfter = StoreV2(address(proxy)).hasRole(address(manager), ROLES_MANAGER);
        assertTrue(roleAfter, "role kept after upgrade");
        assertTrue(manager.trySet(address(proxy), address(0x5678)), "gated call still succeeds");
        assertEq(StoreV2(address(proxy)).gnsStaking(), address(0x5678), "gnsStaking set by the manager");
        console2.log("patched hasRole after upgrade (1 = kept)");
        console2.log(roleAfter ? 1 : 0);
    }

    /// The patched layout matches StoreV1: _initialized, _initializing and gns pack into slot 0,
    /// accessControl is slot 1 in both, gnsStaking slot 2 in both, linkErc677 takes fresh slot 3.
    /// The role key StoreV1 wrote is the key StoreV2 reads, and gnsStaking survives the upgrade.
    function test_patched_layoutKeepsMappingSlot() public {
        StoreV1 v1 = new StoreV1();
        StoreV2 v2 = new StoreV2();
        DiamondProxy proxy = new DiamondProxy();
        Manager manager = new Manager();

        proxy.upgradeTo(address(v1));
        StoreV1(address(proxy)).grantRole(address(manager), ROLES_MANAGER);
        bytes32 inner = keccak256(abi.encode(address(manager), uint256(1)));
        bytes32 roleKey = keccak256(abi.encode(uint256(ROLES_MANAGER), inner));
        assertEq(uint256(vm.load(address(proxy), roleKey)), 1, "StoreV1 wrote the role under mapping slot 1");
        assertTrue(manager.trySet(address(proxy), address(0x1234)), "manager sets gnsStaking under StoreV1");

        proxy.upgradeTo(address(v2));
        assertTrue(StoreV2(address(proxy)).hasRole(address(manager), ROLES_MANAGER), "StoreV2 reads the same key");
        assertTrue(StoreV2(address(proxy)).accessControl(address(manager), ROLES_MANAGER), "public getter agrees");
        assertEq(StoreV2(address(proxy)).gnsStaking(), address(0x1234), "gnsStaking value survives the upgrade");

        assertTrue(manager.trySet(address(proxy), address(0xBEEF)), "manager sets gnsStaking under StoreV2");
        assertEq(StoreV2(address(proxy)).gnsStaking(), address(0xBEEF), "gnsStaking getter");
        assertEq(address(uint160(uint256(vm.load(address(proxy), bytes32(uint256(2)))))), address(0xBEEF), "gnsStaking in slot 2");
        assertEq(StoreV2(address(proxy)).linkErc677(), address(0), "linkErc677 fresh slot 3");
    }

    /// The role gate still enforces: an account that was never granted ROLES_MANAGER cannot
    /// call setGnsStaking through the upgraded proxy.
    function test_patched_roleGateStillRejectsOutsiders() public {
        StoreV1 v1 = new StoreV1();
        StoreV2 v2 = new StoreV2();
        DiamondProxy proxy = new DiamondProxy();
        Manager manager = new Manager();
        Manager outsider = new Manager();

        proxy.upgradeTo(address(v1));
        StoreV1(address(proxy)).grantRole(address(manager), ROLES_MANAGER);
        proxy.upgradeTo(address(v2));

        assertFalse(StoreV2(address(proxy)).hasRole(address(outsider), ROLES_MANAGER), "outsider has no role");
        assertFalse(outsider.trySet(address(proxy), address(0xBAD)), "outsider is rejected");
        vm.expectRevert(LostRole.selector);
        StoreV2(address(proxy)).setGnsStaking(address(0xBAD));
        assertEq(StoreV2(address(proxy)).gnsStaking(), address(0), "gnsStaking untouched");
    }
}

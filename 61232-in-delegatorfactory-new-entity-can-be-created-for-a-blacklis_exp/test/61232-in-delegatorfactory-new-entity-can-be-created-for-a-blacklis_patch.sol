// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DelegatorFactory.create
// reverts DelegatorFactory__VersionBlacklisted when blacklisted[type_] is set, the
// check Suzaku shipped in suzaku-core commit 292d5b7. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/61232-in-delegatorfactory-new-entity-can-be-created-for-a-blacklis.sol";

// Patch verification for finding 61232 (DelegatorFactory.create ignores a blacklisted version).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61232-in-delegatorfactory-new-entity-can-be-created-for-a-blacklis_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding61232PatchTest is Test {
    /// Same attack, patched factory: create reverts, so the clone is never registered
    /// and the treasury keeps N. Setup is applied first so the harm assertion is
    /// visible after the revert; run() itself is the same call sequence.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.token().mint(address(e.treasury()), e.N());
        vm.startPrank(address(e));
        e.factory().whitelist(address(e.impl()));
        e.factory().blacklist(0);
        vm.stopPrank();

        bytes memory data = abi.encode(address(e.treasury()), address(e), e.N());
        DelegatorFactory factory = e.factory();
        vm.prank(address(e));
        vm.expectRevert(DelegatorFactory.DelegatorFactory__VersionBlacklisted.selector);
        factory.create(0, data);

        assertTrue(e.factory().blacklisted(0), "version stays blacklisted");
        assertEq(e.factory().totalEntities(), 0, "no entity registered");
        assertEq(e.token().balanceOf(address(e)), 0, "operator received nothing");
        assertEq(e.token().balanceOf(address(e.treasury())), e.N(), "treasury keeps 1000 SZK");

        Exploit same = new Exploit();
        vm.expectRevert(DelegatorFactory.DelegatorFactory__VersionBlacklisted.selector);
        same.run();
        assertEq(same.token().balanceOf(address(same)), 0, "run moved nothing");
        assertEq(same.factory().totalEntities(), 0, "run registered no entity");
    }

    /// Honest create of a version that is not blacklisted still clones, registers,
    /// and initializes the entity. After the owner blacklists that version, create
    /// reverts and a later version can still be created.
    function test_patched_createStillWorksForOpenVersions() public {
        Token token = new Token("Suzaku", "SZK", 18);
        DelegatorFactory factory = new DelegatorFactory(address(this));
        VaultEntity impl0 = new VaultEntity(address(factory), 0);
        Treasury treasury = new Treasury(token, factory);
        token.mint(address(treasury), 1000 ether);
        factory.whitelist(address(impl0));

        bytes memory data = abi.encode(address(treasury), address(this), uint256(1000 ether));
        address entity0 = factory.create(0, data);

        assertTrue(factory.isEntity(entity0), "open version became an entity");
        assertEq(factory.totalEntities(), 1, "one entity");
        assertEq(token.balanceOf(address(this)), 1000 ether, "initialize released N");
        assertEq(token.balanceOf(address(treasury)), 0, "treasury paid the honest create");

        factory.blacklist(0);
        token.mint(address(treasury), 1000 ether);
        (bool ok, bytes memory ret) =
            address(factory).call(abi.encodeWithSelector(factory.create.selector, uint64(0), data));
        assertFalse(ok, "blacklisted version must revert");
        assertEq(bytes4(ret), DelegatorFactory.DelegatorFactory__VersionBlacklisted.selector);
        assertEq(factory.totalEntities(), 1, "blacklist did not add an entity");
        assertEq(token.balanceOf(address(treasury)), 1000 ether, "treasury kept the second mint");

        VaultEntity impl1 = new VaultEntity(address(factory), 1);
        factory.whitelist(address(impl1));
        address entity1 = factory.create(1, data);
        assertTrue(factory.isEntity(entity1), "later open version still creates");
        assertEq(factory.totalEntities(), 2, "second entity registered");
        assertEq(token.balanceOf(address(this)), 2000 ether, "second initialize released N");
        assertEq(token.balanceOf(address(treasury)), 0, "treasury paid the later version");
    }
}

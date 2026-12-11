// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): `_authorizeUpgrade` carries
// `onlyOwner`, the fix Basin shipped in PR #138 (commit 4eca74c). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/36913-h-01-wellupgradeable-can-be-upgraded-by-anyone-code4rena-bas.sol";

// Patch verification for finding 36913 (WellUpgradeable can be upgraded by anyone).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/36913-h-01-wellupgradeable-can-be-upgraded-by-anyone-code4rena-bas_exp.sol.
//
// Run offline: forge test --offline -vv
contract WellUpgradeablePatchTest is Test {
    /// Same attack, patched Well: the unrelated third party's upgradeTo reverts in
    /// `onlyOwner`, so the live proxy keeps running the legitimate implementation.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        WellUpgradeable well = WellUpgradeable(address(e.proxy()));
        address legit = e.well1Clone();
        assertEq(well.getImplementation(), legit, "setup: proxy on the legitimate implementation");
        assertEq(well.owner(), address(e), "setup: the Well's deployer owns it");
        assertTrue(address(e.attacker()) != well.owner(), "setup: the third party is not the owner");

        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        e.run();

        // The proxy was not hijacked: still the legitimate implementation.
        assertEq(well.getImplementation(), legit, "implementation unchanged");
        assertTrue(well.getImplementation() != e.well2Clone(), "not the attacker's implementation");
    }

    /// The upgrade path still works for the Well's owner, and the existing "what is being
    /// upgraded to" checks still apply to the owner.
    function test_patched_ownerCanStillUpgrade() public {
        Aquifer aquifer = new Aquifer();
        WellUpgradeable impl1 = new WellUpgradeable(aquifer); // owner = this test (deployer)
        address well1Clone = aquifer.boreWell(address(impl1));
        Proxy proxy = new Proxy(well1Clone);
        WellUpgradeable well = WellUpgradeable(address(proxy));

        WellUpgradeable impl2 = new WellUpgradeable(aquifer);
        address well2Clone = aquifer.boreWell(address(impl2));

        assertEq(well.owner(), address(this), "owner");

        // A non-owner is rejected.
        vm.prank(makeAddr("user"));
        vm.expectRevert(bytes("Ownable: caller is not the owner"));
        well.upgradeTo(well2Clone);
        assertEq(well.getImplementation(), well1Clone, "non-owner did not upgrade");

        // The owner cannot upgrade to an implementation that was not bored by the Aquifer.
        vm.expectRevert(bytes("New implementation must be a well implmentation"));
        well.upgradeTo(address(impl2));

        // The owner upgrades to a registered well.
        well.upgradeTo(well2Clone);
        assertEq(well.getImplementation(), well2Clone, "owner upgraded the proxy");
    }
}

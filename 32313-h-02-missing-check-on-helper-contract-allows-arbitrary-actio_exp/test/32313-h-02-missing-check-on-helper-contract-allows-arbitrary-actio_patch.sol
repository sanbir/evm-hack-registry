// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): MagnetarOptionModule.
// exitPositionAndRemoveCollateral() checks marketHelper against the Cluster whitelist,
// as it already did for bigBang (and as Tapioca's other Magnetar modules do for the
// helper). Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio.sol";

/// An honest helper: encodes a removeCollateral for exactly the user and amount asked.
contract HonestMarketHelper is IMarketHelper {
    function removeCollateral(address from, address to, uint256 share)
        external
        pure
        returns (Module[] memory modules, bytes[] memory calls)
    {
        modules = new Module[](1);
        calls = new bytes[](1);
        modules[0] = Module.RemoveCollateral;
        calls[0] = abi.encode(from, to, share);
    }
}

// Patch verification for finding 32313 (unwhitelisted marketHelper in
// MagnetarOptionModule.exitPositionAndRemoveCollateral).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/32313-h-02-missing-check-on-helper-contract-allows-arbitrary-actio_exp.sol.
//
// Run offline: forge test --offline -vv
contract MarketHelperWhitelistPatchTest is Test {
    /// Same attack, patched Magnetar: the unwhitelisted helper is rejected before it
    /// can build a payload, so the victim keeps all collateral.
    function test_patched_exploitBlocked() public {
        Exploit exp = new Exploit();
        BigBang bb = exp.bigBang();
        address victim = exp.VICTIM();
        address attacker = exp.ATTACKER();
        uint256 coll = exp.COLLATERAL();

        vm.expectRevert(bytes("Magnetar_TargetNotWhitelisted(marketHelper)"));
        exp.run();

        assertEq(bb.collateralOf(victim), coll, "victim keeps 500 collateral");
        assertEq(bb.freeCollateral(attacker), 0, "attacker received nothing");
        assertEq(bb.freeCollateral(address(exp)), 0, "exploit received nothing");
        assertEq(bb.allowanceBorrow(victim, address(exp.magnetar())), type(uint256).max, "victim approval untouched");
    }

    /// The patched Magnetar still serves honest users: with a whitelisted helper a user
    /// removes their own collateral through Magnetar, spending their approval.
    function test_patched_whitelistedHelperRemovesOwnCollateral() public {
        Cluster cluster = new Cluster();
        BigBang bb = new BigBang();
        MagnetarOptionModule magnetar = new MagnetarOptionModule(cluster);
        HonestMarketHelper helper = new HonestMarketHelper();
        cluster.setWhitelisted(address(bb), true);
        cluster.setWhitelisted(address(helper), true);

        address user = address(0xB0B);
        bb.seed(user, 100 ether);
        vm.prank(user);
        bb.approveBorrow(address(magnetar), 40 ether);

        vm.prank(user);
        magnetar.exitPositionAndRemoveCollateral(user, address(bb), address(helper), 40 ether, user);

        assertEq(bb.collateralOf(user), 60 ether, "collateral reduced by 40");
        assertEq(bb.freeCollateral(user), 40 ether, "user received 40");
        assertEq(bb.allowanceBorrow(user, address(magnetar)), 0, "approval spent");
    }

    /// The check is on the helper's address: even an honest helper must be whitelisted.
    function test_patched_unwhitelistedHelperRejected() public {
        Cluster cluster = new Cluster();
        BigBang bb = new BigBang();
        MagnetarOptionModule magnetar = new MagnetarOptionModule(cluster);
        HonestMarketHelper helper = new HonestMarketHelper();
        cluster.setWhitelisted(address(bb), true);

        address user = address(0xB0B);
        bb.seed(user, 100 ether);
        vm.prank(user);
        bb.approveBorrow(address(magnetar), 40 ether);

        vm.prank(user);
        vm.expectRevert(bytes("Magnetar_TargetNotWhitelisted(marketHelper)"));
        magnetar.exitPositionAndRemoveCollateral(user, address(bb), address(helper), 40 ether, user);
        assertEq(bb.collateralOf(user), 100 ether, "collateral untouched");
    }
}

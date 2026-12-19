// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): NativeVault.slashAssets
// burns totalAssetsToSlash itself and no longer reverts when the handler differs
// from the operator-chosen slashStore, the change Karak shipped by removing
// SlashStore. Everything else is the vulnerable file, including the Exploit.
import "../patch/src/test/41066-h-02-the-operator-can-create-a-nativevault-that-can-be-silen.sol";

// Patch verification for finding 41066 (an operator-chosen slashStore made NativeVault unslashable).
// The control (the slash reverts on the original code) is the PoC's own test,
// test/41066-h-02-the-operator-can-create-a-nativevault-that-can-be-silen_exp.sol.
//
// Run offline: forge test --offline -vv
contract KarakUnslashableVaultPatchTest is Test {
    address constant ETH = address(0xDeaDbeefdEAdbeefdEadbEEFdeadbeEFdEaDbeeF);
    address constant LEGIT_HANDLER = address(0x1111);
    address constant MANAGER = address(0xB0B);
    address constant NODE_IMPL = address(0xC0DE);

    /// Same attack, patched vault: the slash is applied, so the exploit's check that
    /// the slash reverted fails and no SHIELD is minted.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        Shield shield = exploit.shield();

        vm.expectRevert(bytes("slash unexpectedly succeeded"));
        exploit.run();

        assertEq(shield.totalSupply(), 0, "no SHIELD minted");
        assertEq(shield.balanceOf(address(this)), 0, "attacker received nothing");
        assertEq(exploit.stakeShielded(), 0, "no stake recorded as shielded");
        assertEq(address(exploit.badVault()), address(0), "poisoned vault rolled back");
        assertFalse(exploit.slashReverted(), "success flag rolled back");
        console2.log("shield supply", shield.totalSupply());
    }

    /// Honest and mismatched slashStore vaults both burn the requested stake.
    function test_patched_slashingStillWorks() public {
        Core core = new Core();
        core.allowlistAsset(ETH, LEGIT_HANDLER);

        NativeVault honest = _deploy(core, LEGIT_HANDLER);
        honest.stake(100 ether);
        _slash(core, honest, 10 ether);
        assertEq(honest.totalAssets(), 90 ether, "honest vault 100 -> 90");

        NativeVault poisoned = _deploy(core, address(666));
        poisoned.stake(100 ether);
        _slash(core, poisoned, 10 ether);
        assertEq(poisoned.totalAssets(), 90 ether, "mismatched slashStore 100 -> 90");

        console2.log("honest totalAssets", honest.totalAssets());
        console2.log("poisoned totalAssets", poisoned.totalAssets());
    }

    function _deploy(Core core, address slashStore) internal returns (NativeVault v) {
        Core.VaultConfig[] memory cfgs = new Core.VaultConfig[](1);
        cfgs[0] = Core.VaultConfig({
            asset: ETH,
            operator: address(this),
            extraData: abi.encode(MANAGER, slashStore, NODE_IMPL)
        });
        address[] memory vaults = core.deployVaults(cfgs);
        v = NativeVault(vaults[0]);
    }

    function _slash(Core core, NativeVault vault, uint256 amount) internal {
        address[] memory vaults = new address[](1);
        vaults[0] = address(vault);
        uint256[] memory amts = new uint256[](1);
        amts[0] = amount;
        core.finalizeSlashing(vaults, amts);
    }
}

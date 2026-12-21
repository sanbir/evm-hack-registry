// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultAdapter.rate
// stores index and lastUpdate per vault, the isolation CAP Labs shipped in
// PR #100. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/61535-unvalidated-vault-address-interest-rate.sol";

// Patch verification for finding 61535 (unvalidated vault address in VaultAdapter.rate).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/61535-unvalidated-vault-address-interest-rate_exp.sol.
//
// Run offline: forge test --offline -vv
contract HonestVault is IVaultRate {
    function currentUtilizationIndex(address) external pure returns (uint256) {
        return 2 ether;
    }

    function utilization(address) external pure returns (uint256) {
        return 1 ether;
    }
}

contract VaultAdapterRatePatchTest is Test {
    /// Same attack, patched adapter: rate() still answers from the caller-supplied
    /// vault, but the crafted index is written to that vault's own slot. The shared
    /// lastIndex stays 0, so run() reverts and confirmed is never set.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        VaultAdapter adapter = exploit.adapter();
        MaliciousVault malicious = exploit.malicious();

        vm.expectRevert(bytes("crafted index not recorded"));
        exploit.run();

        assertEq(adapter.lastIndex(), 0, "shared lastIndex unchanged");
        assertEq(adapter.lastUpdate(), 0, "shared lastUpdate unchanged");
        assertEq(adapter.vaultIndex(address(malicious)), 0, "run rolled back");
        assertFalse(exploit.confirmed(), "harm invariant not reached");
        assertEq(exploit.observedRate(), 0, "observedRate rolled back");
    }

    /// An honest vault still gets a rate, and a later malicious call cannot
    /// overwrite that vault's stored index or the shared lastIndex slot.
    function test_patched_honestVaultRateStillWorks() public {
        VaultAdapter adapter = new VaultAdapter();
        HonestVault honest = new HonestVault();
        MaliciousVault malicious = new MaliciousVault();
        address asset = address(0xCAFE);

        uint256 first = adapter.rate(address(honest), asset);
        assertEq(first, 1 ether, "honest utilization");
        assertEq(adapter.vaultIndex(address(honest)), 2 ether, "honest index stored");
        assertEq(adapter.vaultLastUpdate(address(honest)), block.timestamp, "honest lastUpdate");
        assertEq(adapter.lastIndex(), 0, "shared lastIndex unused");

        vm.warp(block.timestamp + 2);
        uint256 second = adapter.rate(address(honest), asset);
        // elapsed = 2, index unchanged: (2e18 - 2e18) / 2 = 0
        assertEq(second, 0, "averaged utilization after warp");
        assertEq(adapter.vaultIndex(address(honest)), 2 ether, "honest index kept");

        uint256 crafted = adapter.rate(address(malicious), asset);
        assertEq(crafted, 1_000_000 ether, "direct malicious quote still computed");
        assertEq(adapter.vaultIndex(address(malicious)), 1_000_000 ether, "malicious slot isolated");
        assertEq(adapter.vaultIndex(address(honest)), 2 ether, "honest slot untouched");
        assertEq(adapter.lastIndex(), 0, "shared lastIndex still unused");
        assertEq(adapter.utilizationMultiplier(), 1e18, "multiplier unchanged");
    }
}

// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): Vault.totalAssets
// adds only this vault's positions via Agent.valueFor(1), as Pashov H-04
// recommends. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/53322-h-04-cross-vault-misattribution-leads-to-incorrect-omovaults.sol";

// Patch verification for finding 53322 (totalAssets counts every position on the agent).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/53322-h-04-cross-vault-misattribution-leads-to-incorrect-omovaults_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding53322PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched vault: totalAssets reports 140, so the exploit's
    /// check that it got 200 reverts and the 60 over-value marker is never minted.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("reports 200"));
        e.run();

        // The run was rolled back: no vault or marker was stored, and SINK was
        // never credited the 60 that the overstated total would have marked.
        assertEq(address(e.vault()), address(0), "run rolled back");
        assertEq(address(e.marker()), address(0), "no marker");

        // The same inputs the exploit builds now value this vault at 140.
        Agent agent = new Agent();
        Vault vault = new Vault(agent);
        uint256 quoted = vault.totalAssets();
        assertEq(quoted, 140 ether, "100 cash plus this vault's 40");
        assertEq(vault.reported(), 140 ether, "stored 140");
        assertEq(vault.lastAccount(), 40 ether, "other vault's 60 excluded");
        assertEq(agent.getPositionValue(address(vault)), 100 ether, "agent still holds both vaults");
        assertEq(agent.valueFor(2), 60 ether, "the other vault's 60 is still on the agent");
    }

    /// An honest totalAssets still adds this vault's cash and this vault's
    /// positions, and a second read returns the same 140.
    function test_patched_totalAssetsCountsOnlyThisVault() public {
        Agent agent = new Agent();
        Vault vault = new Vault(agent);

        uint256 first = vault.totalAssets();
        assertEq(first, 140 ether, "100 cash plus this vault's 40");
        assertEq(vault.lastHoldings(), 100 ether, "cash");
        assertEq(vault.lastAccount(), 40 ether, "this vault's positions");
        assertEq(vault.reported(), 140 ether, "stored");
        assertEq(vault.calls(), 1, "one read");

        uint256 second = vault.totalAssets();
        assertEq(second, 140 ether, "repeat read");
        assertEq(vault.calls(), 2, "second read");
        assertEq(agent.valueFor(1), 40 ether, "vault 1 share unchanged");
    }
}

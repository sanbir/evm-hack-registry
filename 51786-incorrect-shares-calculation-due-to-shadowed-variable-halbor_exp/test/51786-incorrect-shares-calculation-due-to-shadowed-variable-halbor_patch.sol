// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): preview assigns the
// elapsed day count to the outer daysSinceLastDeposit instead of declaring a
// second variable, the change Halborn recommended and the published StakingVault
// already uses. Everything else is byte-for-byte the vulnerable file, including
// the Exploit and the attack it runs.
import "../patch/src/test/51786-incorrect-shares-calculation-due-to-shadowed-variable-halbor.sol";

// Patch verification for finding 51786 (shadowed daysSinceLastDeposit skips share decay).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/51786-incorrect-shares-calculation-due-to-shadowed-variable-halbor_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding51786PatchTest is Test {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d;

    /// Same attack, patched Vault: two elapsed days mint 9930 ether, so run()
    /// reverts on require(minted == STAKE, "no decay") and the 70 extra shares
    /// are never written to the sink.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();

        vm.expectRevert(bytes("no decay"));
        e.run();

        assertEq(address(e.vault()), address(0), "run rolled back the vault deploy");
        assertEq(address(e.marker()), address(0), "run rolled back the marker deploy");

        Vault vault = new Vault();
        uint256 minted = vault.preview(2, e.STAKE());
        assertEq(minted, 9930 ether, "two decay days mint 9930");
        assertEq(vault.outerDays(), 2, "outer days are 2");
        assertEq(vault.innerDays(), 2, "inner days are 2");
        assertEq(vault.rate(), 9930, "rate decayed twice");
        assertEq(vault.lastMinted(), 9930 ether, "last mint is 9930");
        assertTrue(minted != e.STAKE(), "full stake is not minted");

        ShareMarker marker = new ShareMarker();
        assertEq(marker.balanceOf(SINK), 0, "sink has no extra shares");

        console2.log("patched mint after two days");
        console2.log(minted);
        console2.log("patched outerDays");
        console2.log(vault.outerDays());
        console2.log("patched rate");
        console2.log(vault.rate());
        console2.log("patched sink extra shares");
        console2.log(marker.balanceOf(SINK));
    }

    /// Honest preview still mints the full stake when no day has elapsed, decays
    /// two days to 9930, and caps a long gap at 599 iterations.
    function test_patched_previewDecaysAndCapsElapsedDays() public {
        Vault vault = new Vault();

        assertEq(vault.preview(0, 10000 ether), 10000 ether, "no elapsed day keeps the stake");
        assertEq(vault.outerDays(), 0, "zero elapsed leaves outer days at 0");
        assertEq(vault.rate(), 10000, "no decay when elapsed is 0");

        assertEq(vault.preview(2, 10000 ether), 9930 ether, "two days mint 9930");
        assertEq(vault.outerDays(), 2, "outer days follow the elapsed count");
        assertEq(vault.rate(), 9930, "two 9965/10000 steps");

        uint256 capped = vault.preview(600, 10000 ether);
        uint256 r = 10000;
        for (uint256 i = 0; i < 599; i++) {
            r = (r * 9965) / 10000;
        }
        assertEq(vault.outerDays(), 599, "elapsed days cap at 599");
        assertEq(vault.rate(), r, "599 decay steps");
        assertEq(capped, 10000 ether * r / 10000, "mint uses the capped rate");
        assertEq(new VaultFixed().preview(2, 10000 ether), 9930 ether, "control still mints 9930");
    }
}

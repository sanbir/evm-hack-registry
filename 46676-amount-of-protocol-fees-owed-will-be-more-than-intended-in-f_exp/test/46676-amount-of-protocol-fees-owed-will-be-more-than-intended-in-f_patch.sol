// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): ERC4626i.claimProtocolFees
// uses the campaign start as lastUpdated when feeRewardsLastClaimed is still 0, as the
// Cantina recommendation asks. Everything else is byte-for-byte the vulnerable file,
// including the Exploit and the run it performs.
import "../patch/src/test/46676-amount-of-protocol-fees-owed-will-be-more-than-intended-in-f.sol";

// Patch verification for finding 46676 (Royco ERC4626i first protocol-fee claim).
// The control (the first claim bills from timestamp 0 on the original code) is the PoC's
// own test, test/46676-amount-of-protocol-fees-owed-will-be-more-than-intended-in-f_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding46676PatchTest is Test {
    uint256 internal constant START = 1_700_000_000;
    uint256 internal constant END = 1_700_086_400;
    uint256 internal constant RATE = 1e12;
    uint256 internal constant FAIR = 86_400 * RATE; // 0.0864 tokens
    uint256 internal constant BILLED = END * RATE; // 1,700.0864 tokens

    /// Same run, patched vault: elapsed is 86,400 seconds, not the end timestamp, so the
    /// exploit's check that it saw the buggy elapsed fails and the whole run is rolled back.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset asset = e.asset();
        address treasury = address(e.treasury());
        ERC4626i vault = e.vault();

        vm.expectRevert(bytes("elapsed"));
        e.run();

        // Nothing was billed: the treasury holds no tokens, no claim was recorded.
        assertEq(asset.balanceOf(treasury), 0, "treasury paid nothing");
        assertEq(vault.feeRewardsLastClaimed(1), 0, "no claim recorded");

        // The same state the exploit builds, on the patched vault, without the exploit's checks.
        vault.configure(treasury, 1, START, END, RATE);
        asset.mint(address(vault), BILLED);
        vault.claimProtocolFees(1);

        assertEq(vault.elapsedSeen(), END - START, "elapsed is the campaign length");
        assertEq(vault.amountOwed(), FAIR, "owed is the one-day fee");
        assertEq(asset.balanceOf(treasury), FAIR, "treasury paid 0.0864");
        assertEq(asset.balanceOf(address(vault)), 1_700 ether, "depositors keep 1,700");
        console2.log("patched first claim pays (wei)", vault.amountOwed());
        console2.log("vault keeps (wei)", asset.balanceOf(address(vault)));
    }

    /// Later claims are unchanged: once a claim is recorded, the next one bills only the
    /// seconds since it, and claiming twice for the same window pays nothing more.
    function test_patched_laterClaimsBillOnlyNewTime() public {
        Asset asset = new Asset();
        Treasury treasury = new Treasury();
        ERC4626i vault = new ERC4626i(asset);
        asset.mint(address(vault), 10 ether);

        vault.configure(address(treasury), 7, START, END, RATE);
        vault.claimProtocolFees(7);
        assertEq(asset.balanceOf(address(treasury)), FAIR, "first claim: one day");
        assertEq(vault.feeRewardsLastClaimed(7), END, "claim recorded at end");

        // Claiming again with nothing new pays 0.
        vault.claimProtocolFees(7);
        assertEq(vault.amountOwed(), 0, "repeat claim owes 0");
        assertEq(asset.balanceOf(address(treasury)), FAIR, "no double payment");

        // The campaign is extended by one more day: the next claim bills that day only.
        vault.configure(address(treasury), 7, START, END + 86_400, RATE);
        vault.claimProtocolFees(7);
        assertEq(vault.amountOwed(), FAIR, "second day");
        assertEq(asset.balanceOf(address(treasury)), 2 * FAIR, "two days in total");
        assertEq(asset.balanceOf(address(vault)), 10 ether - 2 * FAIR, "vault pays only the fee");
    }
}

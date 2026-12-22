// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): VaultYield.harvest() prices the
// yield on the vault's share balance (`shares`) instead of on the assets deposited
// (`totalDeposits`). Everything else is byte-for-byte the vulnerable file, including the
// Exploit and the attack it runs.
import {Exploit, Token, VaultYield, Receiver} from
    "../patch/src/test/66503-h-02-harvestyield-incorrectly-uses-total-deposits-when-calc.sol";

// Patch verification for finding 66503 (harvest yield priced on assets, not shares).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/66503-h-02-harvestyield-incorrectly-uses-total-deposits-when-calc_exp.sol.
//
// Run: forge test --offline -vv
contract Finding66503PatchTest is Test {
    /// Same Exploit, same state (1 asset deposited, 0.95 shares, price 1.0 -> 1.1), patched
    /// vault: harvest books 0.095, so the PoC's own check `booked == 0.1` reverts and the
    /// whole run is rolled back. No principal leaves the vault.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        VaultYield vault = e.vault();
        Token asset = e.asset();
        address pool = address(e.pool());
        assertEq(vault.pricePerShare(), 1.1 ether, "setup: price 1.1");
        assertEq(vault.totalDeposits(), 1 ether, "setup: totalDeposits holds assets");

        vm.expectRevert(bytes("books 0.1 yield"));
        e.run();

        assertEq(vault.unclaimedRewards(), 0, "nothing booked");
        assertEq(vault.assets(), 1.045 ether, "vault assets unchanged");
        assertEq(asset.balanceOf(address(vault)), 1.045 ether, "vault balance unchanged");
        assertEq(asset.balanceOf(pool), 0, "lending pool received nothing");
    }

    /// The same harvest called directly on the patched vault (no PoC assertions): it books
    /// the fair 0.095 and leaves exactly the 0.95 principal, even though totalDeposits still
    /// holds the 1.0 assets deposited.
    function test_patched_harvestBooksShareYield() public {
        Token asset = new Token("asset");
        Receiver pool = new Receiver(asset);
        VaultYield vault = new VaultYield(asset, address(pool));
        asset.mint(address(vault), 1.045 ether);
        vault.load(0.95 ether, 1.045 ether, 1 ether, 1 ether);

        vault.harvest();
        assertEq(vault.unclaimedRewards(), 0.095 ether, "yield = 0.95 shares * 0.1");
        assertEq(vault.assets(), 0.95 ether, "principal 0.95 remains");
        assertEq(asset.balanceOf(address(pool)), 0.095 ether, "lending pool receives 0.095");
        assertEq(vault.lastSharePrice(), 1.1 ether, "high-water price recorded");
        assertEq(vault.pricePerShare(), 1 ether, "price per share back to 1.0");
        assertEq(vault.totalDeposits(), 1 ether, "deposit record untouched");

        // No new gain: a second harvest books nothing.
        vault.harvest();
        assertEq(vault.unclaimedRewards(), 0.095 ether, "no double counting");
        assertEq(vault.assets(), 0.95 ether, "principal still 0.95");
    }

    /// First harvest initialises the recorded price and moves no funds.
    function test_patched_firstHarvestInitialisesPrice() public {
        Token asset = new Token("asset");
        Receiver pool = new Receiver(asset);
        VaultYield vault = new VaultYield(asset, address(pool));
        asset.mint(address(vault), 1 ether);
        vault.load(0.95 ether, 1 ether, 1 ether, 0);

        vault.harvest();
        assertEq(vault.lastSharePrice(), vault.pricePerShare(), "price recorded");
        assertEq(vault.unclaimedRewards(), 0, "nothing booked");
        assertEq(asset.balanceOf(address(pool)), 0, "nothing withdrawn");
    }
}
